import { Module } from "@nestjs/common";
import { SalesController } from "./sales.controller";
import { SalesService } from "./sales.service";
import { SaleAttemptReconciliationService } from "./sale-attempt-reconciliation.service";
import { SaleReconciliationObligationService } from "./sale-reconciliation-obligation.service";
import { SalesAdminController } from "./sales-admin.controller";
import { SalesPublicController } from "./sales-public.controller";
import { OpenSalesTicketsController } from "./open-sales-tickets.controller";
import { OpenSalesTicketsService } from "./open-sales-tickets.service";
import { TerminalResolutionService } from "../terminals/terminal-resolution.service";
import { PriceListsModule } from "../price-lists/price-lists.module";

@Module({
  imports: [PriceListsModule],
  controllers: [
    // La ruta literal `/sales/open-tickets` debe registrarse ANTES de
    // `SalesController` (que declara `@Get(":id")` con ParseUUIDPipe); si no,
    // Express la interpreta como una venta con id "open-tickets" y responde
    // 400 en lugar de devolver los tickets.
    OpenSalesTicketsController,
    SalesController,
    SalesAdminController,
    SalesPublicController,
  ],
  providers: [
    SalesService,
    SaleAttemptReconciliationService,
    SaleReconciliationObligationService,
    OpenSalesTicketsService,
    TerminalResolutionService,
  ],
})
export class SalesModule {}
