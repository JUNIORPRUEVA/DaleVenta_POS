import {
  BadRequestException,
  ConflictException,
  ForbiddenException,
  Injectable,
  Optional,
  ServiceUnavailableException,
  UnauthorizedException,
} from "@nestjs/common";
import { JwtService } from "@nestjs/jwt";
import { randomUUID, createHash, randomBytes } from "node:crypto";
import * as fs from "node:fs/promises";
import { resolve, join, relative, isAbsolute } from "node:path";
import { PrismaService } from "../prisma/prisma.service";
import { R2Service } from "../storage/r2.service";
import {
  CompanyMemberRole,
  CompanyMemberStatus,
  Prisma,
  Role,
} from "@prisma/client";
import * as bcrypt from "bcryptjs";
import { ConfigService } from "@nestjs/config";
import { JwtUser } from "./jwt-user.type";
import { OfflineCashPermitService } from './offline-cash-permit.service';
import { LicenseService } from "../license/license.service";
import { RedisService } from "../common/redis/redis.service";
import { PasswordResetEmailService } from "./password-reset-email.service";
import { provisionZeroConfigForNewCompany } from "../inventory/zero-config-inventory";
import {
  ONBOARDING_STATUS,
  ONBOARDING_STEP_STATUS,
  TUTORIAL_STATUS,
  shouldRequireOnboarding,
} from "../onboarding/onboarding.constants";
import { UsageTelemetryService } from "../usage-telemetry/usage-telemetry.service";

const PASSWORD_RESET_GENERIC_MESSAGE =
  "Si tu cuenta permite recuperación por correo, recibirás las instrucciones correspondientes. De lo contrario, contacta al administrador de tu empresa.";
const PASSWORD_RESET_TOKEN_TTL_MS = 30 * 60 * 1000;
const OFFLINE_EMERGENCY_POLICY_VERSION = "offline-safe-48h.v1";
const OFFLINE_EMERGENCY_TTL_MS = 48 * 60 * 60 * 1000;

@Injectable()
export class AuthService {
  private readonly passwordResetMemoryRateLimit = new Map<string, number>();

  constructor(
    private readonly prisma: PrismaService,
    private readonly jwt: JwtService,
    private readonly config: ConfigService,
    private readonly r2: R2Service,
    private readonly licenses: LicenseService,
    private readonly redis: RedisService,
    private readonly passwordResetEmail: PasswordResetEmailService,
    @Optional()
    private readonly telemetry?: UsageTelemetryService,
    @Optional()
    private readonly cashPermits?: OfflineCashPermitService,
  ) {}

  async login(identifier: string, password: string) {
    const normalizedIdentifier = identifier.trim().toLowerCase();
    const user = await this.findUserForLogin(normalizedIdentifier);
    if (!user) throw new UnauthorizedException("Invalid credentials");
    if (user.blocked === true) {
      throw new UnauthorizedException({
        code: "USER_BLOCKED",
        message: "User blocked",
      });
    }

    const ok = await bcrypt.compare(password, user.passwordHash);
    if (!ok) throw new UnauthorizedException("Invalid credentials");

    const session = this.resolveCompanySession(user);
    // La demo **no** se abre sola al entrar: la crea el registro o una accion
    // administrativa explicita. Asi una empresa antigua sin fechas de prueba no
    // recibe siete dias nuevos por cerrar sesion y volver a abrir.
    const sessionRecord = await this.createAuthSession(
      user.id,
      session.activeCompany?.id ?? user.companyId ?? null,
    );
    const accessToken = await this.jwt.signAsync({
      sub: user.id,
      companyId: session.activeCompany?.id ?? user.companyId,
      email: user.email,
      role: session.effectiveRole,
      memberRole: session.activeMembership?.role ?? null,
      sessionId: sessionRecord.sessionId,
      tokenType: "access",
    });

    const refreshToken = await this.signRefreshToken(
      user.id,
      sessionRecord.sessionId,
    );
    await this.storeRefreshHash(sessionRecord.sessionId, refreshToken);
    const loginCompanyId = session.activeCompany?.id ?? user.companyId ?? null;
    if (loginCompanyId) {
      await this.telemetry?.enqueueEvent({
        companyId: loginCompanyId,
        actorUserId: user.id,
        eventType: "USER_LOGIN_SUCCESS",
        entityType: "auth_session",
        entityId: sessionRecord.sessionId,
        feature: "AUTH",
        platform: "api",
        metadata: { session_id: sessionRecord.sessionId },
      });
    }

    return {
      accessToken,
      refreshToken,
      user: this.toAuthUser(user, session),
      companies: session.companies,
      activeCompany: session.activeCompany,
      activeMembership: session.activeMembership,
      requiresCompanyCreation: session.companies.length === 0,
      requiresCompanySelection:
        session.companies.length > 1 && !session.activeCompany,
      requiresOnboarding: session.activeCompany?.onboardingCompleted === false,
    };
  }

  async refresh(refreshToken: string) {
    let payload: JwtUser;

    try {
      payload = await this.jwt.verifyAsync<JwtUser>(refreshToken);
    } catch {
      throw new UnauthorizedException("Invalid refresh token");
    }

    if (payload.tokenType !== "refresh") {
      throw new UnauthorizedException("Invalid refresh token");
    }

    const user = await this.findUserForRefresh(payload.sub);
    if (!user || user.blocked === true)
      throw new UnauthorizedException({
        code: "USER_BLOCKED",
        message: "User blocked",
      });
    const sessionId = (payload.sessionId ?? "").trim();
    if (!sessionId) throw new UnauthorizedException("Invalid refresh token");
    const existingSession = await this.prisma.authSession.findFirst({
      where: {
        id: sessionId,
        userId: user.id,
        revokedAt: null,
        expiresAt: { gt: new Date() },
      },
      select: { id: true, refreshTokenHash: true, tokenFamily: true },
    });
    if (!existingSession)
      throw new UnauthorizedException("Invalid refresh token");
    if (
      existingSession.refreshTokenHash !== this.hashRefreshToken(refreshToken)
    ) {
      await this.prisma.authSession.updateMany({
        where: { tokenFamily: existingSession.tokenFamily, revokedAt: null },
        data: {
          revokedAt: new Date(),
          revocationReason: "refresh_replay_detected",
        },
      });
      throw new UnauthorizedException("Invalid refresh token");
    }

    const session = this.resolveCompanySession(user);
    // El token se renueva igual para una licencia vencida o una cuenta
    // suspendida: la restriccion de rutas la aplica el interceptor, no el JWT.
    const nextSessionRecord = await this.rotateAuthSession(existingSession.id);
    const accessToken = await this.jwt.signAsync({
      sub: user.id,
      companyId: session.activeCompany?.id ?? user.companyId,
      email: user.email,
      role: session.effectiveRole,
      memberRole: session.activeMembership?.role ?? null,
      sessionId: nextSessionRecord.sessionId,
      tokenType: "access",
    });

    const newRefreshToken = await this.signRefreshToken(
      user.id,
      nextSessionRecord.sessionId,
    );
    await this.storeRefreshHash(nextSessionRecord.sessionId, newRefreshToken);

    return {
      accessToken,
      refreshToken: newRefreshToken,
      user: this.toAuthUser(user, session),
      companies: session.companies,
      activeCompany: session.activeCompany,
      activeMembership: session.activeMembership,
      requiresCompanyCreation: session.companies.length === 0,
      requiresCompanySelection:
        session.companies.length > 1 && !session.activeCompany,
      requiresOnboarding: session.activeCompany?.onboardingCompleted === false,
    };
  }

  async me(userId: string) {
    const user = await this.findUserForMe(userId);
    if (!user) throw new UnauthorizedException("No autorizado");
    return user;
  }

  /**
   * Revoca la sesión actual del usuario (logout voluntario).
   *
   * Solo afecta a la sesión del token que hace la petición: las sesiones de
   * otros dispositivos viven en familias de tokens distintas y no se tocan.
   * Idempotente: si la sesión ya estaba revocada o no existe, responde ok.
   */
  async logout(user: { id?: string | null; sessionId?: string | null }) {
    const userId = (user.id ?? "").trim();
    const sessionId = (user.sessionId ?? "").trim();
    if (!userId || !sessionId) return { ok: true };
    await this.prisma.authSession.updateMany({
      where: { id: sessionId, userId, revokedAt: null },
      data: { revokedAt: new Date(), revocationReason: "user_logout" },
    });
    return { ok: true };
  }

  async authorizeOfflineEmergency(
    user: {
      id?: string | null;
      companyId?: string | null;
      role?: Role | string | null;
      memberRole?: string | null;
      sessionId?: string | null;
    },
    client: {
      deviceFingerprint?: string | null;
      platform?: string | null;
      appVersion?: string | null;
    },
  ) {
    const userId = (user.id ?? "").trim();
    const companyId = (user.companyId ?? "").trim();
    const sessionId = (user.sessionId ?? "").trim();
    const deviceFingerprint = (client.deviceFingerprint ?? "").trim();
    if (!userId || !companyId || !sessionId) {
      throw new UnauthorizedException("Sesión incompleta");
    }
    if (!deviceFingerprint) {
      throw new BadRequestException(
        "Este dispositivo no pudo identificarse para operar offline.",
      );
    }

    const now = new Date();
    const [session, activeUser] = await Promise.all([
      this.prisma.authSession.findFirst({
        where: {
          id: sessionId,
          userId,
          companyId,
          revokedAt: null,
          expiresAt: { gt: now },
        },
        select: { id: true, expiresAt: true },
      }),
      this.prisma.user.findFirst({
        where: {
          id: userId,
          blocked: false,
          OR: [
            { companyId },
            {
              companyMemberships: {
                some: { companyId, status: CompanyMemberStatus.ACTIVE },
              },
            },
          ],
        },
        select: { id: true, userPermissions: true },
      }),
    ]);
    if (!session || !activeUser) {
      throw new UnauthorizedException("Sesión no autorizada para offline");
    }

    await this.licenses.assertCompanyCanUseApp(companyId);
    // Advertise the protocol only when the additive database expansion exists.
    // No tenant data is queried here; permissions remain in allowedOperations.
    const schema = await this.prisma.$queryRaw<{ ready: boolean; cash_ready?: boolean }[]>`
      SELECT (
        (SELECT count(*) FROM information_schema.columns
         WHERE table_schema = current_schema()
           AND ((table_name = 'Product' AND column_name = 'create_payload_hash')
             OR (table_name = 'inventory_movements' AND column_name IN ('operation_id', 'operation_payload_hash')))) = 3
        AND EXISTS (SELECT 1 FROM pg_indexes WHERE schemaname = current_schema()
          AND indexname = 'inventory_movements_company_operation_key')
      ) AS ready,
      EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema=current_schema()
        AND table_name='cash_sessions' AND column_name='offline_opening_evidence_hash') AS cash_ready
    `;
    const advancedReady = schema[0]?.ready === true;
    const validUntil = new Date(now.getTime() + OFFLINE_EMERGENCY_TTL_MS);
    const canOpenCash = ['ADMIN', 'CAJERO', 'ASISTENTE', 'VENDEDOR'].includes(`${user.role}`);
    const cashOpenPermit = canOpenCash && schema[0]?.cash_ready === true ? this.cashPermits?.issue({
      companyId, userId, sessionId, deviceFingerprint,
      validFrom: now.toISOString(), validUntil: validUntil.toISOString(),
    }) ?? null : null;

    return {
      authorized: true,
      policyVersion: OFFLINE_EMERGENCY_POLICY_VERSION,
      companyId,
      userId,
      sessionId,
      deviceFingerprint,
      serverUtc: now.toISOString(),
      validUntilUtc: validUntil.toISOString(),
      maxOfflineHours: 48,
      ...(cashOpenPermit ? { cashOpenPermit } : {}),
      capabilities: {
        protocolVersion: 2,
        minimumClientProtocol: 2,
        productOperationId: advancedReady,
        productPayloadHash: advancedReady,
        inventoryOperationId: advancedReady,
        inventoryPayloadHash: advancedReady,
        stableProductIdentity: advancedReady,
        dependentSync: advancedReady,
      },
      allowedOperations: [
        "sales.create",
        ...(cashOpenPermit ? ['cash.open'] : []),
        ...(["ADMIN", "ASISTENTE"].includes(`${user.role}`) ||
        (activeUser.userPermissions as Record<string, unknown> | null)?.editProducts === true
          ? ["catalog.products.create"] : []),
        ...(["ADMIN", "ASISTENTE"].includes(`${user.role}`) ||
        (activeUser.userPermissions as Record<string, unknown> | null)?.addStock === true
          ? ["catalog.products.stock"] : []),
      ],
      platform: (client.platform ?? "").trim() || null,
      appVersion: (client.appVersion ?? "").trim() || null,
    };
  }

  async forgotPassword(
    rawEmail: string,
    request: { ipAddress?: string | null; userAgent?: string | null } = {},
  ) {
    const email = (rawEmail ?? "").trim().toLowerCase();
    if (!email || !email.includes("@")) {
      return { ok: true, message: PASSWORD_RESET_GENERIC_MESSAGE };
    }

    const rateAllowed = await this.consumePasswordResetRateLimit(
      `forgot:${this.hashResetToken(email)}:${request.ipAddress ?? "unknown"}`,
      60,
    );
    const ipRateAllowed = await this.consumePasswordResetRateLimit(
      `forgot-ip:${request.ipAddress ?? "unknown"}`,
      10,
    );
    if (!rateAllowed || !ipRateAllowed) {
      return { ok: true, message: PASSWORD_RESET_GENERIC_MESSAGE };
    }

    const owner = await this.findPasswordResetOwner(email);
    if (!owner) {
      await this.auditPasswordReset({
        action: "PASSWORD_RESET_REQUEST_IGNORED",
        email,
        reason: "not_owner_or_not_found",
        ipAddress: request.ipAddress,
        userAgent: request.userAgent,
      });
      return { ok: true, message: PASSWORD_RESET_GENERIC_MESSAGE };
    }

    const token = this.generateResetToken();
    const tokenHash = this.hashResetToken(token);
    const now = new Date();
    const expiresAt = new Date(now.getTime() + PASSWORD_RESET_TOKEN_TTL_MS);

    await this.prisma.$transaction(async (tx) => {
      await (tx as any).passwordResetToken.updateMany({
        where: {
          userId: owner.id,
          usedAt: null,
          revokedAt: null,
        },
        data: {
          revokedAt: now,
          revocationReason: "superseded",
        },
      });

      await (tx as any).passwordResetToken.create({
        data: {
          userId: owner.id,
          companyId: owner.companyId,
          tokenHash,
          expiresAt,
          requestedIp: request.ipAddress ?? null,
          requestedUserAgent: request.userAgent ?? null,
        },
      });
    });

    const resetUrl = this.buildPasswordResetUrl(token);
    const emailResult = await this.passwordResetEmail.sendPasswordResetEmail({
      to: owner.email,
      resetUrl,
    });

    await this.auditPasswordReset({
      action: "PASSWORD_RESET_REQUESTED",
      userId: owner.id,
      companyId: owner.companyId,
      email,
      reason: emailResult.sent ? "email_sent" : "email_not_configured",
      ipAddress: request.ipAddress,
      userAgent: request.userAgent,
    });

    return { ok: true, message: PASSWORD_RESET_GENERIC_MESSAGE };
  }

  async resetPassword(
    rawToken: string,
    rawPassword: string,
    request: { ipAddress?: string | null; userAgent?: string | null } = {},
  ) {
    const token = (rawToken ?? "").trim();
    const password = rawPassword ?? "";
    if (!token) throw new BadRequestException("Token inválido o expirado");
    if (password.length < 8) {
      throw new BadRequestException(
        "La contrasena debe tener al menos 8 caracteres",
      );
    }

    const rateAllowed = await this.consumePasswordResetRateLimit(
      `reset:${this.hashResetToken(token)}:${request.ipAddress ?? "unknown"}`,
      30,
    );
    if (!rateAllowed)
      throw new BadRequestException("Token inválido o expirado");

    const now = new Date();
    const tokenHash = this.hashResetToken(token);
    const resetToken = await (this.prisma as any).passwordResetToken.findUnique(
      {
        where: { tokenHash },
        include: {
          user: {
            select: {
              id: true,
              email: true,
              blocked: true,
              companyMemberships: {
                where: {
                  status: CompanyMemberStatus.ACTIVE,
                  role: CompanyMemberRole.OWNER,
                },
                select: { companyId: true },
              },
            },
          },
        },
      },
    );

    if (
      !resetToken ||
      resetToken.usedAt != null ||
      resetToken.revokedAt != null ||
      resetToken.expiresAt <= now ||
      resetToken.user?.blocked === true ||
      !resetToken.user?.companyMemberships?.some(
        (membership: { companyId: string }) =>
          membership.companyId === resetToken.companyId,
      )
    ) {
      await this.auditPasswordReset({
        action: "PASSWORD_RESET_FAILED",
        companyId: resetToken?.companyId ?? null,
        userId: resetToken?.userId ?? null,
        reason: "invalid_expired_used_or_not_owner",
        ipAddress: request.ipAddress,
        userAgent: request.userAgent,
      });
      throw new BadRequestException("Token inválido o expirado");
    }

    const passwordHash = await bcrypt.hash(password, 10);

    await this.prisma.$transaction(async (tx) => {
      const updated = await (tx as any).passwordResetToken.updateMany({
        where: {
          id: resetToken.id,
          usedAt: null,
          revokedAt: null,
          expiresAt: { gt: now },
        },
        data: {
          usedAt: now,
          usedIp: request.ipAddress ?? null,
          usedUserAgent: request.userAgent ?? null,
        },
      });

      if (updated.count !== 1) {
        throw new BadRequestException("Token inválido o expirado");
      }

      await tx.user.update({
        where: { id: resetToken.userId },
        data: { passwordHash },
        select: { id: true },
      });

      await tx.authSession.updateMany({
        where: { userId: resetToken.userId, revokedAt: null },
        data: {
          revokedAt: now,
          revocationReason: "password_reset",
        },
      });
    });

    await this.auditPasswordReset({
      action: "PASSWORD_RESET_COMPLETED",
      userId: resetToken.userId,
      companyId: resetToken.companyId,
      reason: "password_updated",
      ipAddress: request.ipAddress,
      userAgent: request.userAgent,
    });

    return { ok: true };
  }

  async deletionPreview(userId: string, activeCompanyId?: string | null) {
    const user = await this.findAccountDeletionUser(userId);
    if (!user) throw new UnauthorizedException("No autorizado");

    const memberships = user.companyMemberships.filter(
      (membership) => membership.status === CompanyMemberStatus.ACTIVE,
    );
    const activeMembership =
      memberships.find(
        (membership) => membership.companyId === activeCompanyId,
      ) ??
      memberships.find(
        (membership) => membership.companyId === user.companyId,
      ) ??
      memberships[0] ??
      null;

    if (!activeMembership) {
      return {
        mode: "personal_account",
        memberships: 0,
        activeCompanyId: null,
        activeCompanyRole: null,
        isOnlyOwner: false,
        companyWillBeDeleted: false,
        requiresCompanyConfirmationPhrase: false,
        blockingOwnedCompanies: 0,
        affectedDataCategories: ["personal profile", "sessions"],
      };
    }

    const ownerCount = await this.prisma.companyMember.count({
      where: {
        companyId: activeMembership.companyId,
        role: CompanyMemberRole.OWNER,
        status: CompanyMemberStatus.ACTIVE,
      },
    });
    const isOnlyOwner =
      activeMembership.role === CompanyMemberRole.OWNER && ownerCount <= 1;

    const blockingOwnedCompanies = await this.countSoleOwnedCompanies(user.id);

    return {
      mode: isOnlyOwner ? "company_and_personal_account" : "personal_account",
      memberships: memberships.length,
      activeCompanyId: activeMembership.companyId,
      activeCompanyRole: activeMembership.role,
      isOnlyOwner,
      companyWillBeDeleted: isOnlyOwner,
      requiresCompanyConfirmationPhrase: isOnlyOwner,
      blockingOwnedCompanies,
      affectedDataCategories: isOnlyOwner
        ? [
            "company settings",
            "products",
            "clients",
            "sales",
            "purchases",
            "cash",
            "payroll",
            "documents",
            "uploads metadata",
          ]
        : ["personal profile", "company memberships", "sessions"],
    };
  }

  async deleteAccount(
    userId: string,
    activeCompanyId: string | null | undefined,
    dto: {
      password?: unknown;
      confirmationPhrase?: unknown;
      idempotencyKey?: unknown;
    },
  ) {
    const password = typeof dto.password === "string" ? dto.password : "";
    if (!password)
      throw new BadRequestException("La contrasena es obligatoria");

    const user = await this.findAccountDeletionUser(userId);
    if (!user) throw new UnauthorizedException("No autorizado");

    const passwordOk = await bcrypt.compare(password, user.passwordHash);
    if (!passwordOk) throw new UnauthorizedException("Credenciales invalidas");

    const memberships = user.companyMemberships.filter(
      (membership) => membership.status === CompanyMemberStatus.ACTIVE,
    );
    const activeMembership =
      memberships.find(
        (membership) => membership.companyId === activeCompanyId,
      ) ??
      memberships.find(
        (membership) => membership.companyId === user.companyId,
      ) ??
      memberships[0] ??
      null;

    if (
      !activeMembership ||
      activeMembership.role !== CompanyMemberRole.OWNER
    ) {
      throw new ForbiddenException(
        "Solo el responsable de la empresa puede eliminar esta cuenta",
      );
    }

    const soleOwnedCompanyIds = await this.findSoleOwnedCompanyIds(user.id);
    const activeCompanyIsSoleOwned =
      !!activeMembership &&
      soleOwnedCompanyIds.includes(activeMembership.companyId);

    if (soleOwnedCompanyIds.length > (activeCompanyIsSoleOwned ? 1 : 0)) {
      throw new ConflictException(
        "Transfiere o elimina primero las otras empresas donde eres el unico propietario",
      );
    }

    if (activeCompanyIsSoleOwned) {
      const phrase =
        typeof dto.confirmationPhrase === "string"
          ? dto.confirmationPhrase.trim()
          : "";
      if (phrase !== "DELETE MY COMPANY") {
        throw new BadRequestException(
          "Debes confirmar escribiendo DELETE MY COMPANY",
        );
      }
    }

    const deletionReceiptId = `del_${Date.now()}_${Math.random()
      .toString(36)
      .slice(2, 10)}`;

    await this.prisma.$transaction(async (tx) => {
      if (activeCompanyIsSoleOwned && activeMembership) {
        await this.cleanupCompanyStorage(activeMembership.companyId);
        await this.deleteCompanyOwnedRows(tx, activeMembership.companyId);
        await tx.authSession.updateMany({
          where: { companyId: activeMembership.companyId, revokedAt: null },
          data: { revokedAt: new Date(), revocationReason: "company_deleted" },
        });
        await tx.companyMember.deleteMany({
          where: { companyId: activeMembership.companyId },
        });
        await tx.company.delete({ where: { id: activeMembership.companyId } });
      }

      await tx.companyMember.updateMany({
        where: { userId: user.id },
        data: { status: CompanyMemberStatus.REMOVED },
      });

      await tx.authSession.updateMany({
        where: { userId: user.id, revokedAt: null },
        data: { revokedAt: new Date(), revocationReason: "account_deleted" },
      });

      await tx.user.update({
        where: { id: user.id },
        data: {
          blocked: true,
          companyId: null,
          email: `deleted-${user.id}@deleted.local`,
          nombreCompleto: "Usuario eliminado",
          telefono: "eliminado",
          numeroFlota: null,
          telefonoFamiliar: null,
          cedula: null,
          fotoCedulaUrl: null,
          fotoLicenciaUrl: null,
          fotoPersonalUrl: null,
          workContractSignatureUrl: null,
          userPermissions: Prisma.DbNull,
        },
      });
    });

    return {
      ok: true,
      deletionReceiptId,
      companyDeleted: activeCompanyIsSoleOwned,
    };
  }

  async registerBusiness(dto: {
    firstName?: string;
    lastName?: string;
    email?: string;
    phone?: string;
    password?: string;
    confirmPassword?: string;
    commercialName?: string;
    legalName?: string;
    taxId?: string;
    businessPhone?: string;
    businessEmail?: string;
    country?: string;
    province?: string;
    city?: string;
    address?: string;
    currency?: string;
    timezone?: string;
    locale?: string;
    businessType?: string;
  }) {
    const email = (dto.email ?? "").trim().toLowerCase();
    const password = dto.password ?? "";
    const confirmPassword = dto.confirmPassword ?? "";
    const firstName = (dto.firstName ?? "").trim();
    const lastName = (dto.lastName ?? "").trim();
    const phone = (dto.phone ?? "").trim();
    const commercialName = (dto.commercialName ?? "").trim();

    if (!firstName)
      throw new BadRequestException(
        "El nombre de la persona responsable es obligatorio",
      );
    if (!email || !email.includes("@"))
      throw new BadRequestException("Correo invalido");
    if (!phone) throw new BadRequestException("El WhatsApp es obligatorio");
    if (password.length < 8)
      throw new BadRequestException(
        "La contrasena debe tener al menos 8 caracteres",
      );
    if (password !== confirmPassword)
      throw new BadRequestException("Las contrasenas no coinciden");
    if (!commercialName)
      throw new BadRequestException("El nombre comercial es obligatorio");

    const existingUser = await this.prisma.user.findUnique({
      where: { email },
      select: { id: true },
    });
    if (existingUser)
      throw new ConflictException("Ya existe una cuenta con este correo");

    const baseSlug = this.slugify(commercialName);
    const passwordHash = await bcrypt.hash(password, 10);
    const fullName = `${firstName} ${lastName}`.trim();
    await this.prisma.$transaction(async (tx) => {
      // Only new registrations receive the catalog baseline. Existing companies
      // without a plan retain their legacy access; never backfill them here.
      const initialPlan = await tx.licensePlan.findUnique({
        where: { code: "basico" },
      });
      if (!initialPlan || !initialPlan.active) {
        throw new ServiceUnavailableException({
          code: "REGISTRATION_PLAN_UNAVAILABLE",
          message: "No se pudo preparar el plan inicial. Intenta de nuevo más tarde.",
        });
      }
      const company = await tx.company.create({
        data: {
          name: commercialName,
          slug: await this.nextCompanySlug(tx, baseSlug),
          status: "ACTIVE",
          plan: "STANDARD",
          planCode: initialPlan.code,
          planCatalogVersion: initialPlan.version,
          licenseStatus: "TRIAL",
          trialStartedAt: new Date(),
          trialEndsAt: new Date(Date.now() + 7 * 24 * 60 * 60 * 1000),
          maxUsers: initialPlan.maxUsers,
          maxProducts: initialPlan.maxProducts,
          maxWarehouses: initialPlan.maxWarehouses,
          onboardingRequired: true,
          onboardingStatus: ONBOARDING_STATUS.WELCOME_PENDING,
          onboardingCompanyStep: ONBOARDING_STEP_STATUS.PENDING,
          onboardingBillingStep: ONBOARDING_STEP_STATUS.PENDING,
          onboardingProductStep: ONBOARDING_STEP_STATUS.PENDING,
          onboardingReadyStep: ONBOARDING_STEP_STATUS.PENDING,
          tutorialStatus: TUTORIAL_STATUS.PENDING,
        },
      });

      const user = await tx.user.create({
        data: {
          companyId: company.id,
          email,
          passwordHash,
          nombreCompleto: fullName,
          telefono: phone,
          edad: 0,
          role: Role.ADMIN,
          blocked: false,
          tieneHijos: false,
          estaCasado: false,
          casaPropia: false,
          vehiculo: false,
          licenciaConducir: false,
        },
      });

      await tx.companyMember.create({
        data: {
          userId: user.id,
          companyId: company.id,
          role: CompanyMemberRole.OWNER,
          status: CompanyMemberStatus.ACTIVE,
          joinedAt: new Date(),
        },
      });

      await tx.appConfig.create({
        data: {
          id: `company_${company.id}`,
          companyId: company.id,
          companyName: commercialName,
          rnc: (dto.taxId ?? "").trim(),
          phone: (dto.businessPhone ?? phone).trim(),
          address: [dto.address, dto.city, dto.province, dto.country]
            .map((value) => (value ?? "").trim())
            .filter(Boolean)
            .join(", "),
          description: (dto.businessType ?? "").trim(),
          websiteUrl: "",
          businessHours: "",
        },
      });

      await provisionZeroConfigForNewCompany(tx, company.id);

      return { company, user };
    });

    return this.login(email, password);
  }

  /* ======================================================================
   * Handoff de sesion sitio web (Astro) -> app Flutter Web
   * ----------------------------------------------------------------------
   * El sitio autentica al usuario contra este API y necesita entregar esa
   * misma sesion a la PWA sin pedir la contrasena otra vez.
   *
   * Diseno:
   *  1. El sitio (autenticado) pide un ticket de un solo uso.
   *  2. El ticket es un valor aleatorio de 256 bits; en la base solo queda
   *     su SHA-256, nunca el valor en claro ni ningun token.
   *  3. La app lo canjea UNA vez dentro de 2 minutos. El canje consume el
   *     ticket de forma atomica y ROTA la sesion, emitiendo un refresh token
   *     nuevo: se conserva la rotacion y la proteccion contra replay.
   *
   * El ticket no otorga permisos nuevos: solo materializa una sesion que ya
   * existia y que sigue sujeta a las mismas validaciones (usuario bloqueado,
   * licencia de la empresa).
   * ==================================================================== */

  private static readonly HANDOFF_TICKET_TTL_MS = 2 * 60 * 1000;

  private hashHandoffTicket(ticket: string) {
    return createHash("sha256").update(ticket).digest("hex");
  }

  /**
   * Emite un ticket de un solo uso para la sesion del token que lo solicita.
   * Cualquier otra sesion del mismo usuario queda intacta.
   */
  async createSessionHandoffTicket(
    user: { id?: string | null; sessionId?: string | null },
    platform = "",
  ) {
    const userId = (user.id ?? "").trim();
    const sessionId = (user.sessionId ?? "").trim();
    if (!userId || !sessionId) {
      throw new UnauthorizedException("Invalid session");
    }

    const session = await this.prisma.authSession.findFirst({
      where: { id: sessionId, userId, revokedAt: null },
      select: { id: true, companyId: true },
    });
    if (!session) throw new UnauthorizedException("Invalid session");

    const ticket = randomBytes(32).toString("base64url");
    const now = new Date();
    const expiresAt = new Date(now.getTime() + AuthService.HANDOFF_TICKET_TTL_MS);

    // Higiene: los tickets vencidos o ya usados del usuario no sirven de nada.
    await this.prisma.sessionHandoffTicket.deleteMany({
      where: {
        userId,
        OR: [{ expiresAt: { lt: now } }, { usedAt: { not: null } }],
      },
    });

    await this.prisma.sessionHandoffTicket.create({
      data: {
        ticketHash: this.hashHandoffTicket(ticket),
        userId,
        companyId: session.companyId,
        sessionId: session.id,
        platform: platform.trim().slice(0, 24),
        expiresAt,
      },
      select: { id: true },
    });

    return {
      ticket,
      expiresIn: Math.floor(AuthService.HANDOFF_TICKET_TTL_MS / 1000),
    };
  }

  /**
   * Canjea un ticket de handoff. Devuelve la misma forma que `login`, con
   * tokens nuevos de una sesion rotada.
   */
  async exchangeSessionHandoffTicket(ticket: string) {
    const raw = (ticket ?? "").trim();
    if (!raw) throw new UnauthorizedException("Invalid handoff ticket");

    const row = await this.prisma.sessionHandoffTicket.findUnique({
      where: { ticketHash: this.hashHandoffTicket(raw) },
      select: {
        id: true,
        userId: true,
        sessionId: true,
        expiresAt: true,
        usedAt: true,
      },
    });
    if (!row || row.usedAt || row.expiresAt.getTime() <= Date.now()) {
      throw new UnauthorizedException("Invalid handoff ticket");
    }

    // Consumo atomico: solo el primer canje gana la carrera.
    const consumed = await this.prisma.sessionHandoffTicket.updateMany({
      where: { id: row.id, usedAt: null },
      data: { usedAt: new Date() },
    });
    if (consumed.count !== 1) {
      throw new UnauthorizedException("Invalid handoff ticket");
    }

    const user = await this.findUserForLoginById(row.userId);
    if (!user) throw new UnauthorizedException("Invalid handoff ticket");
    if (user.blocked === true) {
      throw new UnauthorizedException({
        code: "USER_BLOCKED",
        message: "User blocked",
      });
    }

    const session = this.resolveCompanySession(user);
    // Handoff: se emite el token igual; el interceptor decide que rutas puede
    // usar segun el nivel de licencia (FULL, vencida o suspendida).
    const rotated = await this.rotateAuthSession(row.sessionId);
    const accessToken = await this.jwt.signAsync({
      sub: user.id,
      companyId: session.activeCompany?.id ?? user.companyId,
      email: user.email,
      role: session.effectiveRole,
      memberRole: session.activeMembership?.role ?? null,
      sessionId: rotated.sessionId,
      tokenType: "access",
    });
    const refreshToken = await this.signRefreshToken(
      user.id,
      rotated.sessionId,
    );
    await this.storeRefreshHash(rotated.sessionId, refreshToken);

    return {
      accessToken,
      refreshToken,
      user: this.toAuthUser(user, session),
      companies: session.companies,
      activeCompany: session.activeCompany,
      activeMembership: session.activeMembership,
      requiresCompanyCreation: session.companies.length === 0,
      requiresCompanySelection:
        session.companies.length > 1 && !session.activeCompany,
      requiresOnboarding: session.activeCompany?.onboardingCompleted === false,
    };
  }

  /** Misma proyeccion que `findUserForLogin`, pero por id (handoff). */
  private async findUserForLoginById(userId: string) {
    return this.prisma.user.findUnique({
      where: { id: userId },
      select: {
        id: true,
        email: true,
        passwordHash: true,
        role: true,
        blocked: true,
        companyId: true,
        company: {
          select: {
            id: true,
            name: true,
            slug: true,
            onboardingRequired: true,
            onboardingStatus: true,
          },
        },
        companyMemberships: {
          where: { status: CompanyMemberStatus.ACTIVE },
          include: {
            company: {
              select: {
                id: true,
                name: true,
                slug: true,
                status: true,
                plan: true,
                maxUsers: true,
                onboardingRequired: true,
                onboardingStatus: true,
              },
            },
          },
          orderBy: { joinedAt: "asc" },
        },
      },
    });
  }

  private refreshExpiresIn() {
    return this.config.get<string>("JWT_REFRESH_EXPIRES_IN") ?? "30d";
  }

  private async signRefreshToken(userId: string, sessionId: string) {
    return this.jwt.signAsync(
      { sub: userId, sessionId, tokenType: "refresh" },
      { expiresIn: this.refreshExpiresIn() as any },
    );
  }

  private refreshExpiresAt() {
    const raw = this.refreshExpiresIn().trim();
    const match = raw.match(/^(\d+)([smhd])$/i);
    if (!match) return new Date(Date.now() + 30 * 24 * 60 * 60 * 1000);
    const amount = Number(match[1]);
    const unit = match[2].toLowerCase();
    const multiplier =
      unit === "s"
        ? 1000
        : unit === "m"
          ? 60 * 1000
          : unit === "h"
            ? 60 * 60 * 1000
            : 24 * 60 * 60 * 1000;
    return new Date(Date.now() + amount * multiplier);
  }

  private hashRefreshToken(token: string) {
    return createHash("sha256").update(token).digest("hex");
  }

  private generateResetToken() {
    return randomBytes(32).toString("base64url");
  }

  private hashResetToken(token: string) {
    return createHash("sha256").update(token).digest("hex");
  }

  private async consumePasswordResetRateLimit(key: string, ttlSeconds: number) {
    if (this.redis?.isEnabled()) {
      return this.redis.tryLock(`password-reset:${key}`, ttlSeconds);
    }

    const now = Date.now();
    const until = this.passwordResetMemoryRateLimit.get(key) ?? 0;
    if (until > now) return false;
    this.passwordResetMemoryRateLimit.set(key, now + ttlSeconds * 1000);
    return true;
  }

  private buildPasswordResetUrl(token: string) {
    const configuredBase = (
      this.config.get<string>("PASSWORD_RESET_URL_BASE") ??
      this.config.get<string>("APP_PUBLIC_URL") ??
      this.config.get<string>("FRONTEND_URL") ??
      ""
    ).trim();
    const base = configuredBase || "https://fullposcloud.fulltechrd.com";
    const url = new URL("/reset-password", base);
    url.searchParams.set("token", token);
    return url.toString();
  }

  private async findPasswordResetOwner(email: string) {
    const user = await this.prisma.user.findUnique({
      where: { email },
      select: {
        id: true,
        email: true,
        blocked: true,
        companyId: true,
        companyMemberships: {
          where: {
            role: CompanyMemberRole.OWNER,
            status: CompanyMemberStatus.ACTIVE,
          },
          select: { companyId: true },
          orderBy: { joinedAt: "asc" },
        },
      },
    });

    if (
      !user ||
      user.blocked === true ||
      user.companyMemberships.length === 0
    ) {
      return null;
    }

    const preferred =
      user.companyMemberships.find(
        (membership) => membership.companyId === user.companyId,
      ) ?? user.companyMemberships[0];

    return {
      id: user.id,
      email: user.email,
      companyId: preferred.companyId,
    };
  }

  private async auditPasswordReset(event: {
    action: string;
    userId?: string | null;
    companyId?: string | null;
    email?: string | null;
    reason?: string | null;
    ipAddress?: string | null;
    userAgent?: string | null;
  }) {
    const emailHash = event.email
      ? this.hashResetToken(event.email.trim().toLowerCase())
      : null;
    try {
      await (this.prisma as any).passwordResetAuditLog.create({
        data: {
          action: event.action,
          userId: event.userId ?? null,
          companyId: event.companyId ?? null,
          emailHash,
          reason: event.reason ?? null,
          ipAddress: event.ipAddress ?? null,
          userAgent: event.userAgent ?? null,
        },
      });
    } catch {
      console.info("[password-reset-audit]", {
        timestamp: new Date().toISOString(),
        action: event.action,
        userId: event.userId ?? null,
        companyId: event.companyId ?? null,
        emailHash,
        reason: event.reason ?? null,
      });
    }
  }

  private async createAuthSession(userId: string, companyId: string | null) {
    const row = await this.prisma.authSession.create({
      data: {
        userId,
        companyId,
        tokenFamily: randomUUID(),
        refreshTokenHash: "pending",
        expiresAt: this.refreshExpiresAt(),
      },
      select: { id: true },
    });
    return { sessionId: row.id };
  }

  private async storeRefreshHash(sessionId: string, refreshToken: string) {
    await this.prisma.authSession.update({
      where: { id: sessionId },
      data: { refreshTokenHash: this.hashRefreshToken(refreshToken) },
      select: { id: true },
    });
  }

  private async rotateAuthSession(sessionId: string) {
    const current = await this.prisma.authSession.findUnique({
      where: { id: sessionId },
      select: { userId: true, companyId: true, tokenFamily: true },
    });
    if (!current) throw new UnauthorizedException("Invalid refresh token");
    await this.prisma.authSession.update({
      where: { id: sessionId },
      data: {
        revokedAt: new Date(),
        revocationReason: "refresh_rotated",
        lastUsedAt: new Date(),
      },
      select: { id: true },
    });
    const next = await this.prisma.authSession.create({
      data: {
        userId: current.userId,
        companyId: current.companyId,
        tokenFamily: current.tokenFamily,
        refreshTokenHash: "pending",
        expiresAt: this.refreshExpiresAt(),
      },
      select: { id: true },
    });
    return { sessionId: next.id };
  }

  private async countSoleOwnedCompanies(userId: string) {
    return (await this.findSoleOwnedCompanyIds(userId)).length;
  }

  private async findSoleOwnedCompanyIds(userId: string) {
    const ownerMemberships = await this.prisma.companyMember.findMany({
      where: {
        userId,
        role: CompanyMemberRole.OWNER,
        status: CompanyMemberStatus.ACTIVE,
      },
      select: { companyId: true },
    });

    const soleOwned: string[] = [];
    for (const membership of ownerMemberships) {
      const ownerCount = await this.prisma.companyMember.count({
        where: {
          companyId: membership.companyId,
          role: CompanyMemberRole.OWNER,
          status: CompanyMemberStatus.ACTIVE,
        },
      });
      if (ownerCount <= 1) soleOwned.push(membership.companyId);
    }
    return soleOwned;
  }

  private async deleteCompanyOwnedRows(
    tx: Prisma.TransactionClient,
    companyId: string,
  ) {
    const rows = await tx.$queryRaw<Array<{ table_name: string }>>(Prisma.sql`
      SELECT table_name
      FROM information_schema.columns
      WHERE table_schema = 'public'
        AND column_name = 'company_id'
        AND table_name NOT IN ('companies', 'company_members', 'users')
      ORDER BY table_name ASC
    `);

    for (const row of rows) {
      const tableName = row.table_name;
      if (!/^[a-zA-Z0-9_]+$/.test(tableName)) {
        throw new Error(`Unsafe table name discovered: ${tableName}`);
      }
      await tx.$executeRawUnsafe(
        `DELETE FROM "${tableName}" WHERE company_id = $1`,
        companyId,
      );
    }
  }

  private async cleanupCompanyStorage(companyId: string) {
    await this.r2.deleteAllCompanyObjects(companyId);
    await this.deleteLocalCompanyUploads(companyId);
  }

  private async deleteLocalCompanyUploads(companyId: string) {
    const uploadRoot = this.resolveUploadDir();
    const companiesRoot = resolve(uploadRoot, "companies");
    const companyRoot = resolve(companiesRoot, companyId);
    const pathFromCompaniesRoot = relative(companiesRoot, companyRoot);
    if (
      pathFromCompaniesRoot.startsWith("..") ||
      isAbsolute(pathFromCompaniesRoot)
    ) {
      throw new Error("Unsafe company upload path");
    }

    try {
      await fs.rm(companyRoot, { recursive: true, force: true });
    } catch (error) {
      throw new Error(
        `No se pudo eliminar storage local de empresa: ${error instanceof Error ? error.message : String(error)}`,
      );
    }
  }

  private resolveUploadDir(): string {
    const fromEnv = (
      this.config.get<string>("UPLOAD_DIR") ??
      process.env.UPLOAD_DIR ??
      ""
    ).trim();
    const volumeDir = "/uploads";
    return fromEnv || volumeDir || join(process.cwd(), "uploads");
  }

  private async findAccountDeletionUser(userId: string) {
    return this.prisma.user.findUnique({
      where: { id: userId },
      select: {
        id: true,
        email: true,
        passwordHash: true,
        companyId: true,
        companyMemberships: {
          select: {
            id: true,
            companyId: true,
            role: true,
            status: true,
          },
        },
      },
    });
  }

  private slugify(value: string) {
    const slug = value
      .normalize("NFD")
      .replace(/[\u0300-\u036f]/g, "")
      .toLowerCase()
      .replace(/[^a-z0-9]+/g, "-")
      .replace(/^-+|-+$/g, "")
      .slice(0, 48);
    return slug || `empresa-${Date.now()}`;
  }

  private async nextCompanySlug(
    tx: Prisma.TransactionClient,
    baseSlug: string,
  ) {
    let candidate = baseSlug;
    for (let i = 2; i < 1000; i += 1) {
      const existing = await tx.company.findUnique({
        where: { slug: candidate },
        select: { id: true },
      });
      if (!existing) return candidate;
      candidate = `${baseSlug}-${i}`;
    }
    return `${baseSlug}-${Date.now()}`;
  }

  private mapMemberRoleToLegacyRole(
    role?: CompanyMemberRole | string | null,
  ): Role {
    switch (`${role ?? ""}`.toUpperCase()) {
      case CompanyMemberRole.OWNER:
      case CompanyMemberRole.ADMIN:
      case CompanyMemberRole.MANAGER:
      case CompanyMemberRole.ACCOUNTANT:
      case CompanyMemberRole.WAREHOUSE:
        return Role.ADMIN;
      case CompanyMemberRole.CASHIER:
        return Role.CAJERO;
      case CompanyMemberRole.SELLER:
        return Role.VENDEDOR;
      default:
        return Role.CAJERO;
    }
  }

  private normalizeLegacyRole(role: Role | string): Role {
    return Object.values(Role).includes(role as Role)
      ? (role as Role)
      : Role.CAJERO;
  }

  private resolveCompanySession(user: {
    id: string;
    role: Role | string;
    companyId?: string | null;
    company?: {
      id: string;
      name: string;
      slug: string;
      onboardingRequired?: boolean | null;
      onboardingStatus?: string | null;
    } | null;
    companyMemberships?: Array<{
      id: string;
      role: CompanyMemberRole;
      status: CompanyMemberStatus;
      company: {
        id: string;
        name: string;
        slug: string;
        status: string;
        plan: string;
        maxUsers: number;
        onboardingRequired?: boolean | null;
        onboardingStatus?: string | null;
      };
    }>;
  }) {
    const memberships = (user.companyMemberships ?? []).filter(
      (membership) => membership.status === CompanyMemberStatus.ACTIVE,
    );
    const activeMembership =
      memberships.find(
        (membership) => membership.company.id === user.companyId,
      ) ??
      memberships[0] ??
      null;
    const activeCompany = activeMembership
      ? {
          id: activeMembership.company.id,
          name: activeMembership.company.name,
          slug: activeMembership.company.slug,
          status: activeMembership.company.status,
          plan: activeMembership.company.plan,
          onboardingRequired:
            activeMembership.company.onboardingRequired === true,
          onboardingStatus:
            activeMembership.company.onboardingStatus ??
            ONBOARDING_STATUS.NOT_REQUIRED,
          onboardingCompleted: !shouldRequireOnboarding(
            activeMembership.company,
          ),
          requiresOnboarding: shouldRequireOnboarding(activeMembership.company),
        }
      : user.company
        ? {
            id: user.company.id,
            name: user.company.name,
            slug: user.company.slug,
            status: "ACTIVE",
            plan: "STANDARD",
            onboardingRequired: user.company.onboardingRequired === true,
            onboardingStatus:
              user.company.onboardingStatus ?? ONBOARDING_STATUS.NOT_REQUIRED,
            onboardingCompleted: !shouldRequireOnboarding(user.company),
            requiresOnboarding: shouldRequireOnboarding(user.company),
          }
        : null;
    const companies = memberships.map((membership) => ({
      id: membership.company.id,
      name: membership.company.name,
      slug: membership.company.slug,
      role: membership.role,
      status: membership.status,
      logoUrl: null,
      onboardingRequired: membership.company.onboardingRequired === true,
      onboardingStatus:
        membership.company.onboardingStatus ?? ONBOARDING_STATUS.NOT_REQUIRED,
      onboardingCompleted: !shouldRequireOnboarding(membership.company),
      requiresOnboarding: shouldRequireOnboarding(membership.company),
    }));

    return {
      companies,
      activeCompany,
      activeMembership: activeMembership
        ? {
            id: activeMembership.id,
            role: activeMembership.role,
            status: activeMembership.status,
            companyId: activeMembership.company.id,
          }
        : null,
      effectiveRole: activeMembership
        ? this.mapMemberRoleToLegacyRole(activeMembership.role)
        : this.normalizeLegacyRole(user.role),
    };
  }

  private toAuthUser(
    user: {
      id: string;
      email: string;
      role: Role | string;
      companyId?: string | null;
      company?: {
        id: string;
        name: string;
        slug: string;
        onboardingRequired?: boolean | null;
        onboardingStatus?: string | null;
      } | null;
    },
    session = this.resolveCompanySession(user),
  ) {
    return {
      id: user.id,
      email: user.email,
      role: session.effectiveRole,
      companyRole: session.activeMembership?.role ?? null,
      companyId: session.activeCompany?.id ?? user.companyId ?? null,
      company: session.activeCompany,
    };
  }

  private isMissingUserTable(error: unknown) {
    if (error instanceof Prisma.PrismaClientKnownRequestError) {
      return error.code === "P2021";
    }

    if (typeof error === "object" && error !== null) {
      const value = error as { code?: unknown; message?: unknown };
      const code = typeof value.code === "string" ? value.code : "";
      const message = typeof value.message === "string" ? value.message : "";
      return (
        code === "P2021" ||
        message.includes("does not exist in the current database")
      );
    }

    return false;
  }

  private isMissingBlockedColumn(error: unknown) {
    if (error instanceof Prisma.PrismaClientKnownRequestError) {
      return error.code === "P2022" && error.meta?.column_name === "blocked";
    }

    if (typeof error === "object" && error !== null) {
      const value = error as { code?: unknown; message?: unknown };
      const code = typeof value.code === "string" ? value.code : "";
      const message = typeof value.message === "string" ? value.message : "";
      return (
        code === "P2022" &&
        (message.includes("blocked") ||
          (message.toLowerCase().includes("column") &&
            message.toLowerCase().includes("blocked")))
      );
    }

    return false;
  }

  private async findUserForLogin(email: string) {
    try {
      return await this.prisma.user.findUnique({
        where: { email },
        select: {
          id: true,
          email: true,
          passwordHash: true,
          role: true,
          blocked: true,
          companyId: true,
          company: {
            select: {
              id: true,
              name: true,
              slug: true,
              onboardingRequired: true,
              onboardingStatus: true,
            },
          },
          companyMemberships: {
            where: { status: CompanyMemberStatus.ACTIVE },
            include: {
              company: {
                select: {
                  id: true,
                  name: true,
                  slug: true,
                  status: true,
                  plan: true,
                  maxUsers: true,
                  onboardingRequired: true,
                  onboardingStatus: true,
                },
              },
            },
            orderBy: { joinedAt: "asc" },
          },
        },
      });
    } catch (error) {
      if (this.isMissingBlockedColumn(error)) {
        const row = await this.prisma.user.findUnique({
          where: { email },
          select: {
            id: true,
            email: true,
            passwordHash: true,
            role: true,
            companyId: true,
          },
        });
        if (!row) return null;
        return {
          ...row,
          blocked: false,
        };
      }

      if (!this.isMissingUserTable(error)) throw error;

      const rows = await this.prisma.$queryRaw<
        Array<{
          id: string;
          email: string;
          passwordHash: string;
          role: string;
          blocked: boolean | null;
          companyId: string | null;
        }>
      >(Prisma.sql`
        SELECT id, email, "passwordHash", role, COALESCE(blocked, false) AS blocked, NULL AS "companyId"
        FROM users
        WHERE email = ${email}
        LIMIT 1
      `);

      const row = rows[0];
      if (!row) return null;
      return {
        id: row.id,
        email: row.email,
        passwordHash: row.passwordHash,
        role: row.role,
        blocked: row.blocked ?? false,
        companyId: row.companyId,
        company: null,
      };
    }
  }

  private async findUserForMe(userId: string) {
    try {
      return await this.prisma.user.findUnique({
        where: { id: userId },
        select: {
          id: true,
          email: true,
          role: true,
          companyId: true,
          company: {
            select: {
              id: true,
              name: true,
              slug: true,
              onboardingRequired: true,
              onboardingStatus: true,
            },
          },
          companyMemberships: {
            where: { status: CompanyMemberStatus.ACTIVE },
            include: {
              company: {
                select: {
                  id: true,
                  name: true,
                  slug: true,
                  status: true,
                  plan: true,
                  maxUsers: true,
                  onboardingRequired: true,
                  onboardingStatus: true,
                },
              },
            },
            orderBy: { joinedAt: "asc" },
          },
        },
      });
    } catch (error) {
      if (!this.isMissingUserTable(error)) throw error;

      const rows = await this.prisma.$queryRaw<
        Array<{
          id: string;
          email: string;
          role: string;
          companyId: string | null;
        }>
      >(Prisma.sql`
        SELECT id, email, role, NULL AS "companyId"
        FROM users
        WHERE id::text = ${userId}
        LIMIT 1
      `);

      const row = rows[0];
      if (!row) return null;
      return {
        id: row.id,
        email: row.email,
        role: row.role,
        companyId: row.companyId,
        company: null,
      };
    }
  }

  private async findUserForRefresh(userId: string) {
    try {
      return await this.prisma.user.findUnique({
        where: { id: userId },
        select: {
          id: true,
          email: true,
          role: true,
          blocked: true,
          companyId: true,
          company: {
            select: {
              id: true,
              name: true,
              slug: true,
              onboardingRequired: true,
              onboardingStatus: true,
            },
          },
          companyMemberships: {
            where: { status: CompanyMemberStatus.ACTIVE },
            include: {
              company: {
                select: {
                  id: true,
                  name: true,
                  slug: true,
                  status: true,
                  plan: true,
                  maxUsers: true,
                  onboardingRequired: true,
                  onboardingStatus: true,
                },
              },
            },
            orderBy: { joinedAt: "asc" },
          },
        },
      });
    } catch (error) {
      if (this.isMissingBlockedColumn(error)) {
        const row = await this.prisma.user.findUnique({
          where: { id: userId },
          select: { id: true, email: true, role: true, companyId: true },
        });
        if (!row) return null;
        return { ...row, blocked: false };
      }

      if (!this.isMissingUserTable(error)) throw error;

      const rows = await this.prisma.$queryRaw<
        Array<{
          id: string;
          email: string;
          role: string;
          companyId: string | null;
        }>
      >(Prisma.sql`
        SELECT id, email, role, NULL AS "companyId"
        FROM users
        WHERE id::text = ${userId}
        LIMIT 1
      `);

      const row = rows[0];
      if (!row) return null;
      return {
        id: row.id,
        email: row.email,
        role: row.role as any,
        companyId: row.companyId,
        company: null,
        blocked: false,
      };
    }
  }
}
