import {
  CanActivate,
  ExecutionContext,
  ForbiddenException,
  Injectable,
} from "@nestjs/common";
import { ConfigService } from "@nestjs/config";
import { Reflector } from "@nestjs/core";
import { ITEM_FLAG_PERMISSION_KEY, PERMISSIONS_KEY, ROLES_KEY } from "./roles.decorator";
import { CompanyMemberStatus, Role } from "@prisma/client";
import jwt from "jsonwebtoken";
import { normalizeJwtSecret } from "./jwt.util";
import { PrismaService } from "../prisma/prisma.service";

@Injectable()
export class RolesGuard implements CanActivate {
  constructor(
    private readonly reflector: Reflector,
    private readonly config: ConfigService,
    private readonly prisma: PrismaService,
  ) {}

  private readonly roleAliases: Record<string, Role> = {
    ADMINISTRADOR: Role.ADMIN,
    CASHIER: Role.CAJERO,
    ASSISTANT: Role.ASISTENTE,
    ASSISTENTE: Role.ASISTENTE,
  };

  async canActivate(context: ExecutionContext): Promise<boolean> {
    const requiredRoles = this.reflector.getAllAndOverride<Role[]>(ROLES_KEY, [
      context.getHandler(),
      context.getClass(),
    ]);
    const requiredPermissions = this.reflector.getAllAndOverride<string[]>(
      PERMISSIONS_KEY,
      [context.getHandler(), context.getClass()],
    );
    const request = context.switchToHttp().getRequest();
    const conditional = this.reflector.getAllAndOverride<{ permission: string; flag: string }>(
      ITEM_FLAG_PERMISSION_KEY, [context.getHandler(), context.getClass()],
    );
    const user = request.user as
      | {
          id?: string;
          role?: Role | string;
          companyId?: string | null;
          userPermissions?: unknown;
          adminAuthorized?: boolean;
          authorizedPermissions?: string[];
        }
      | undefined;
    if (this.hasValidAdminAuthorization(request, user, ["selectManualPriceList"])) {
      this.markPermissionAuthorization(user, ["selectManualPriceList"]);
    }
    if (conditional && Array.isArray(request.body?.items) &&
        request.body.items.some((item: unknown) => item !== null && typeof item === "object" &&
          (item as Record<string, unknown>)[conditional.flag] === true)) {
      const permissions = [conditional.permission];
      if (this.normalizeRole(user?.role) !== Role.ADMIN) {
        const granted = await this.hasAnyUserPermission(user, permissions);
        const authorized = granted || this.hasValidAdminAuthorization(request, user, permissions);
        if (!authorized) {
          if (!await this.isOwnedConfirmedSaleReplay(request, user)) {
            throw new ForbiddenException("No tienes permiso para esta acción.");
          }
        } else {
          this.markPermissionAuthorization(user, permissions);
        }
      }
    }
    if (
      (!requiredRoles || requiredRoles.length === 0) &&
      (!requiredPermissions || requiredPermissions.length === 0)
    ) {
      return true;
    }

    const role = this.normalizeRole(user?.role);
    if (!role) {
      throw new ForbiddenException("Missing role");
    }
    if (role === Role.ADMIN) {
      return true;
    }
    if (requiredPermissions?.length) {
      const granted = await this.hasAnyUserPermission(
        user,
        requiredPermissions,
      );
      if (granted) {
        this.markPermissionAuthorization(user, requiredPermissions);
        return true;
      }
      const verifiedPermissions = requiredPermissions.filter(permission =>
        this.hasValidAdminAuthorization(request, user, [permission]));
      if (verifiedPermissions.length > 0) {
        this.markAdminAuthorization(request, user);
        this.markPermissionAuthorization(user, verifiedPermissions);
        return true;
      }
    }
    if (!requiredRoles || requiredRoles.length === 0) {
      throw new ForbiddenException("No tienes permiso para esta acción.");
    }
    if (
      !requiredRoles.some(
        (requiredRole) => this.normalizeRole(requiredRole) === role,
      )
    ) {
      throw new ForbiddenException("No tienes permiso para esta acción.");
    }
    return true;
  }

  private normalizeRole(role?: Role | string | null): Role | null {
    const normalized = `${role ?? ""}`.trim().toUpperCase();
    if (!normalized) return null;
    if (normalized in this.roleAliases) {
      return this.roleAliases[normalized];
    }
    return normalized as Role;
  }

  private async hasAnyUserPermission(
    user:
      | { id?: string; companyId?: string | null; userPermissions?: unknown }
      | undefined,
    permissions: string[],
  ) {
    if (!user?.id || !user.companyId) return false;
    const requested = permissions
      .map((permission) => permission.trim())
      .filter((permission) => permission.length > 0);
    if (requested.length === 0) return false;

    if (Object.prototype.hasOwnProperty.call(user, "userPermissions")) {
      const map = this.normalizeBooleanMap(user.userPermissions);
      return requested.some((permission) => map[permission] === true);
    }

    const row = await this.prisma.user.findFirst({
      where: {
        id: user.id,
        OR: [
          { companyId: user.companyId },
          {
            companyMemberships: {
              some: {
                companyId: user.companyId,
                status: CompanyMemberStatus.ACTIVE,
              },
            },
          },
        ],
      },
      select: { userPermissions: true },
    });

    const map = this.normalizeBooleanMap(row?.userPermissions);
    return requested.some((permission) => map[permission] === true);
  }

  private normalizeBooleanMap(value: unknown) {
    if (typeof value !== "object" || value === null || Array.isArray(value)) {
      return {} as Record<string, boolean>;
    }

    const output: Record<string, boolean> = {};
    for (const [rawKey, rawValue] of Object.entries(
      value as Record<string, unknown>,
    )) {
      const key = rawKey.trim();
      if (!key) continue;
      if (typeof rawValue === "boolean") {
        output[key] = rawValue;
      }
    }
    return output;
  }

  private hasValidAdminAuthorization(
    request: { headers?: Record<string, unknown> },
    user?: { id?: string; companyId?: string | null },
    requiredPermissions: string[] = [],
  ) {
    const tokens = this.authorizationTokens(request.headers);
    const requested = requiredPermissions
      .map((permission) => permission.trim())
      .filter((permission) => permission.length > 0);
    if (
      !user?.id ||
      !user.companyId ||
      tokens.length === 0 ||
      requested.length === 0
    ) {
      return false;
    }
    const secret =
        normalizeJwtSecret(this.config.get<string>("JWT_SECRET")) ??
        "change-me";
    return tokens.some(token => {
      try {
        const payload = jwt.verify(token, secret) as {
        sub?: string;
        companyId?: string;
        tokenType?: string;
        permissions?: unknown;
      };
      const tokenPermissions = Array.isArray(payload.permissions)
        ? payload.permissions
            .map((permission) => `${permission}`.trim())
            .filter((permission) => permission.length > 0)
        : [];
        return (
        payload.tokenType === "admin-authorization" &&
        payload.sub === user.id &&
        payload.companyId === user.companyId &&
        requested.some((permission) => tokenPermissions.includes(permission))
        );
      } catch {
        return false;
      }
    });
  }

  private authorizationTokens(headers?: Record<string, unknown>): string[] {
    const legacy = headers?.["x-admin-authorization"];
    const bundle = headers?.["x-admin-authorizations"];
    const validToken = (value: unknown): value is string =>
      typeof value === "string" && value.length > 0 && value.length <= 4096;
    if (legacy !== undefined && !validToken(legacy)) return [];
    let tokens: string[] = legacy === undefined ? [] : [legacy as string];
    if (bundle !== undefined) {
      if (typeof bundle !== "string" || bundle.length > 32768) return [];
      try {
        const values: unknown = JSON.parse(bundle);
        if (!Array.isArray(values) || values.length > 8 || !values.every(validToken)) return [];
        tokens = [...tokens, ...values];
      } catch {
        return [];
      }
    }
    const unique = [...new Set(tokens)];
    return unique.length <= 8 ? unique : [];
  }

  private async isOwnedConfirmedSaleReplay(
    request: { method?: string; originalUrl?: string; url?: string; body?: { clientRequestId?: unknown } },
    user?: { id?: string; companyId?: string | null },
  ): Promise<boolean> {
    const path = (request.originalUrl ?? request.url ?? "").split("?")[0];
    const requestId = request.body?.clientRequestId;
    if (request.method !== "POST" || !/^\/(?:api\/)?sales\/?$/.test(path) ||
        !user?.id || !user.companyId || typeof requestId !== "string" ||
        !requestId.trim() || requestId.trim().length > 128) return false;
    const existing = await this.prisma.sale.findFirst({
      where: { companyId: user.companyId, clientRequestId: requestId.trim(), userId: user.id },
      select: { id: true },
    });
    // This is only permission to reach the service's immutable replay checks.
    // No write permission is granted when the original row disappears.
    return Boolean(existing);
  }

  private markAdminAuthorization(
    request: Record<string, unknown>,
    user?: { adminAuthorized?: boolean },
  ) {
    if (user) user.adminAuthorized = true;
    request.adminAuthorized = true;
  }

  private markPermissionAuthorization(
    user: { authorizedPermissions?: string[] } | undefined,
    permissions: string[],
  ) {
    if (!user) return;
    const current = new Set(user.authorizedPermissions ?? []);
    for (const permission of permissions) {
      const clean = permission.trim();
      if (clean) current.add(clean);
    }
    user.authorizedPermissions = [...current];
  }
}
