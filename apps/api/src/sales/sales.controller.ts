import {
  Body,
  Controller,
  Delete,
  Get,
  Param,
  ParseUUIDPipe,
  Post,
  Query,
  Req,
  UseGuards,
} from "@nestjs/common";
import { AuthGuard } from "@nestjs/passport";
import { Role } from "@prisma/client";
import { Request } from "express";
import { Permissions, PermissionsWhenItemFlag, Roles } from "../auth/roles.decorator";
import { RolesGuard } from "../auth/roles.guard";
import type { TenantUser } from "../auth/tenant-context";
import { financialMetadataFromRequest } from "../common/financial-legacy-compat";
import { SalesService } from "./sales.service";
import {
  AddCreditPaymentDto,
  CreateSaleDto,
  CreateSaleReturnDto,
} from "./dto/create-sale.dto";
import { CreateSalePdfShareLinkDto } from "./dto/create-sale-pdf-share-link.dto";
import { ReconcileSaleAttemptQueryDto } from "./dto/reconcile-sale-attempt.query.dto";
import {
  CreateSaleAttemptDeclarationDto,
  ListReconciliationObligationsQueryDto,
  ResolveReconciliationObligationDto,
} from "./dto/sale-attempt-declaration.dto";
import { SalesRangeQueryDto } from "./dto/sales-range-query.dto";
import { SaleAttemptReconciliationService } from "./sale-attempt-reconciliation.service";
import { SaleReconciliationObligationService } from "./sale-reconciliation-obligation.service";

@UseGuards(AuthGuard("jwt"), RolesGuard)
@Controller("sales")
export class SalesController {
  constructor(
    private readonly sales: SalesService,
    private readonly saleAttempts: SaleAttemptReconciliationService,
    private readonly saleObligations: SaleReconciliationObligationService,
  ) {}

  @Get()
  listMine(@Req() req: Request, @Query() query: SalesRangeQueryDto) {
    const user = req.user as TenantUser;
    return this.sales.listMine(
      user,
      query.from,
      query.to,
      query.customerId,
      query.includeDeleted === "true",
      query.limit,
      query.page,
    );
  }

  @Get("invoices")
  listInvoices(@Req() req: Request, @Query() query: SalesRangeQueryDto) {
    const user = req.user as TenantUser;
    return this.sales.listInvoices(
      user,
      query.from,
      query.to,
      query.customerId,
      query.includeDeleted === "true",
      query.limit,
      query.page,
    );
  }

  @Get("credits")
  listCredits(@Req() req: Request, @Query("includePaid") includePaid?: string) {
    const user = req.user as TenantUser;
    return this.sales.listCredits(user, includePaid === "true");
  }

  @Get("summary")
  summaryMine(@Req() req: Request, @Query() query: SalesRangeQueryDto) {
    const user = req.user as TenantUser;
    return this.sales.summaryMine(user, query.from, query.to, query.customerId);
  }

  /**
   * Conciliación de un intento de cobro cuyo resultado quedó sin confirmar.
   *
   * ESTRICTAMENTE DE LECTURA: no crea ni modifica ventas, pagos, movimientos ni
   * turnos. Responde CONFIRMED / DEFINITIVELY_REJECTED / NOT_FOUND / UNKNOWN y
   * nunca autoriza a repetir el cobro (`retryAllowed: false`).
   */
  @Get("attempts/:clientRequestId/reconciliation")
  reconcileAttempt(
    @Req() req: Request,
    @Param("clientRequestId") clientRequestId: string,
    @Query() query: ReconcileSaleAttemptQueryDto,
  ) {
    const user = req.user as TenantUser;
    return this.saleAttempts.reconcile(
      user,
      clientRequestId,
      query.expectedTotalSold,
    );
  }

  /**
   * Declaración del encargado: «sí recibí el dinero» de un intento que el
   * servidor no pudo confirmar.
   *
   * Efecto ÚNICO: crea una obligación de conciliación administrativa.
   * No crea venta, ni pago, ni movimiento de caja, ni deuda, ni inventario.
   * Idempotente: reenviar la misma declaración devuelve la obligación existente.
   */
  @Post("attempts/:clientRequestId/declaration")
  declareAttempt(
    @Req() req: Request,
    @Param("clientRequestId") clientRequestId: string,
    @Body() dto: CreateSaleAttemptDeclarationDto,
  ) {
    const user = req.user as TenantUser;
    return this.saleObligations.recordDeclaration(user, clientRequestId, dto);
  }

  /** Obligaciones de conciliación de la empresa del token. */
  @Roles(Role.ADMIN)
  @Get("reconciliation-obligations")
  listReconciliationObligations(
    @Req() req: Request,
    @Query() query: ListReconciliationObligationsQueryDto,
  ) {
    const user = req.user as TenantUser;
    return this.saleObligations.list(user, query.status);
  }

  /** Historial de declaraciones de una obligación (solo lectura). */
  @Roles(Role.ADMIN)
  @Post('reconciliation-obligations/:id/resolve')
  resolveReconciliationObligation(@Req() req: Request, @Param('id', ParseUUIDPipe) id: string,
    @Body() dto: ResolveReconciliationObligationDto) {
    return this.saleObligations.resolve(req.user as TenantUser, id, dto);
  }

  @Roles(Role.ADMIN)
  @Get("reconciliation-obligations/:id/events")
  listReconciliationObligationEvents(
    @Req() req: Request,
    @Param("id") id: string,
  ) {
    const user = req.user as TenantUser;
    return this.saleObligations.listEvents(user, id);
  }

  @Post()
  @PermissionsWhenItemFlag("applyDiscounts", "manualUnitPriceOverride")
  create(@Req() req: Request, @Body() dto: CreateSaleDto) {
    const user = req.user as TenantUser;
    dto.deviceFingerprint ??= this.headerValue(req, "x-client-device-id");
    return this.sales.create(user, dto, financialMetadataFromRequest(req));
  }

  @Post("calculate")
  calculate(@Req() req: Request, @Body() dto: CreateSaleDto) {
    const user = req.user as TenantUser;
    return this.sales.calculate(user, dto);
  }

  @Post("pdf-share-link")
  createPdfShareLink(
    @Req() req: Request,
    @Body() dto: CreateSalePdfShareLinkDto,
  ) {
    const user = req.user as TenantUser;
    const forwardedProto = `${req.headers["x-forwarded-proto"] ?? ""}`
      .split(",")[0]
      .trim();
    const proto = forwardedProto || req.protocol || "http";
    const host = req.get("host") ?? "";
    const requestBaseUrl = host ? `${proto}://${host}` : undefined;
    return this.sales.createInvoicePdfShareLink(user, dto, requestBaseUrl);
  }

  @Roles(Role.ADMIN)
  purgeAllForDebug(@Req() req: Request) {
    const user = req.user as TenantUser;
    return this.sales.purgeAllForDebug(user);
  }

  @Delete(":id")
  @Permissions("cancelSales")
  remove(
    @Req() req: Request,
    @Param("id", new ParseUUIDPipe()) id: string,
  ) {
    const user = req.user as TenantUser;
    return this.sales.remove(user, id);
  }

  @Get(":id")
  getById(@Req() req: Request, @Param("id", new ParseUUIDPipe()) id: string) {
    return this.sales.getById(req.user as TenantUser, id);
  }

  @Post(":id/credit-payments")
  addCreditPayment(
    @Req() req: Request,
    @Param("id", new ParseUUIDPipe()) id: string,
    @Body() dto: AddCreditPaymentDto,
  ) {
    const user = req.user as TenantUser;
    return this.sales.addCreditPayment(
      user,
      id,
      dto,
      financialMetadataFromRequest(req),
    );
  }

  @Post(":id/return")
  @Permissions("refundSales")
  returnSale(
    @Req() req: Request,
    @Param("id", new ParseUUIDPipe()) id: string,
    @Body() dto: CreateSaleReturnDto,
  ) {
    const user = req.user as TenantUser;
    return this.sales.returnSale(user, id, dto, financialMetadataFromRequest(req));
  }

  @Post(":id/refunds/:refundId/fiscal")
  @Permissions("refundSales")
  retryRefundFiscal(@Req() req: Request, @Param("id", new ParseUUIDPipe()) id: string,
    @Param("refundId", new ParseUUIDPipe()) refundId: string) {
    return this.sales.retryRefundFiscal(req.user as TenantUser, id, refundId);
  }

  private headerValue(req: Request, name: string) {
    const value = req.headers[name];
    const text = Array.isArray(value) ? value[0] : value;
    const trimmed = `${text ?? ""}`.trim();
    return trimmed.length > 0 ? trimmed : undefined;
  }
}
