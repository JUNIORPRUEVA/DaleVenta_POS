import { Type } from "class-transformer";
import {
  ArrayMinSize,
  IsArray,
  IsBoolean,
  IsISO8601,
  IsIn,
  IsNumber,
  IsOptional,
  IsString,
  IsUUID,
  MaxLength,
  Matches,
  Min,
  ValidateNested,
} from "class-validator";

export class CreateSaleItemDto {
  @IsOptional()
  @IsBoolean()
  manualUnitPriceOverride?: boolean;

  /** Declaración del vendedor para partidas sin producto de catálogo. */
  @IsOptional()
  @IsIn(["PRODUCT", "SERVICE"])
  manualItemType?: "PRODUCT" | "SERVICE";

  @IsOptional()
  @IsUUID()
  productId?: string;

  @IsOptional()
  @IsIn(["LOCAL", "FULLPOS", "FULLPOS_DIRECT"])
  productSource?: "LOCAL" | "FULLPOS" | "FULLPOS_DIRECT";

  @IsOptional()
  @IsString()
  sourceProductId?: string;

  @IsOptional()
  @IsString()
  productName?: string;

  @Type(() => Number)
  @IsNumber()
  @Min(0.0001)
  qty!: number;

  @Type(() => Number)
  @IsNumber()
  @Min(0)
  priceSoldUnit!: number;

  @IsOptional()
  @Type(() => Number)
  @IsNumber()
  @Min(0)
  costUnitSnapshot?: number;

  /**
   * Precio unitario ORIGINAL antes de un descuento comercial de línea
   * (solo para ventas directas). Permite al backend persistir el descuento
   * comercial real por línea, separado del prorrateo fiscal del descuento
   * general. Ausente ⇒ no hubo descuento de línea en ese producto.
   */
  @IsOptional()
  @Type(() => Number)
  @IsNumber()
  @Min(0)
  originalUnitPriceSnapshot?: number;

  @IsOptional()
  @IsUUID()
  appliedPriceListId?: string;

  @IsOptional()
  @IsString()
  appliedPriceListNameSnapshot?: string;

  @IsOptional()
  @IsUUID()
  appliedPricingRuleId?: string;

  @IsOptional()
  @IsIn(["FIXED_PRICE", "PERCENT_DISCOUNT"])
  appliedPricingRuleMode?: "FIXED_PRICE" | "PERCENT_DISCOUNT";

  @IsOptional()
  @IsString()
  unitCodeSnapshot?: string;

  @IsOptional()
  @IsString()
  unitNameSnapshot?: string;

  @IsOptional()
  @IsString()
  unitSymbolSnapshot?: string;

  @IsOptional()
  @Type(() => Number)
  @IsNumber()
  @Min(0)
  unitPrecisionSnapshot?: number;

  @IsOptional()
  @Type(() => Boolean)
  @IsBoolean()
  inventoryTrackedSnapshot?: boolean;
}

export class CreateSaleDto {
  @IsOptional()
  @IsString()
  clientRequestId?: string;

  @IsOptional()
  @IsString()
  @MaxLength(128)
  @Matches(/\S/)
  posTicketId?: string;

  @IsOptional()
  @IsUUID()
  sourceQuotationId?: string;

  @IsOptional()
  @IsUUID()
  customerId?: string;

  @IsOptional()
  @IsUUID()
  warehouseId?: string;

  @IsOptional()
  @IsUUID()
  terminalId?: string;

  @IsOptional()
  @IsUUID()
  originTerminalId?: string;

  @IsOptional()
  @IsUUID()
  originCashSessionId?: string;

  @IsOptional()
  @IsString()
  deviceFingerprint?: string;

  @IsOptional()
  @IsISO8601()
  saleOccurredAt?: string;

  @IsOptional()
  @IsString()
  note?: string;

  @IsOptional()
  @IsUUID()
  priceListId?: string;

  @IsOptional()
  @IsString()
  priceListNameSnapshot?: string;

  @IsOptional()
  @Type(() => Boolean)
  @IsBoolean()
  priceListManualOverride?: boolean;

  @IsOptional()
  @IsString()
  fiscalVoucherType?: string;

  @IsOptional()
  @IsISO8601()
  sequenceDueDate?: string;

  @IsOptional()
  @IsString()
  ncf?: string;

  @IsOptional()
  @IsString()
  fiscalCustomerTaxId?: string;

  @IsOptional()
  @IsString()
  fiscalCustomerName?: string;

  @IsOptional()
  @IsIn(["cash", "transfer", "mixed", "credit"])
  paymentMethod?: "cash" | "transfer" | "mixed" | "credit";

  @IsOptional()
  @Type(() => Number)
  @IsNumber()
  @Min(0)
  paymentCashAmount?: number;

  @IsOptional()
  @Type(() => Number)
  @IsNumber()
  @Min(0)
  paymentTransferAmount?: number;

  /**
   * Efectivo real entregado por el cliente (tender). Nulo/ausente en
   * clientes/ventas legados que nunca almacenaron el tender. NO es el
   * efectivo neto aplicado a la venta (paymentCashAmount lo conserva).
   */
  @IsOptional()
  @Type(() => Number)
  @IsNumber()
  @Min(0)
  cashReceived?: number;

  /**
   * Devuelta entregada al cliente (change). Se deriva en backend como
   * round2(max(0, cashReceived - paymentCashAmount)) cuando el tender está
   * disponible; si el cliente lo envía se valida contra el valor derivado.
   */
  @IsOptional()
  @Type(() => Number)
  @IsNumber()
  @Min(0)
  changeAmount?: number;

  @IsOptional()
  @Type(() => Number)
  @IsNumber()
  @Min(0)
  creditAmount?: number;

  @IsOptional()
  @Type(() => Number)
  @IsNumber()
  @Min(0)
  expectedTotalSold?: number;

  @IsOptional()
  @Type(() => Number)
  @IsNumber()
  @Min(0)
  globalDiscountAmount?: number;

  @IsArray()
  @ArrayMinSize(1)
  @ValidateNested({ each: true })
  @Type(() => CreateSaleItemDto)
  items!: CreateSaleItemDto[];
}

export class CreateSaleReturnItemDto {
  @IsUUID()
  saleItemId!: string;

  @Type(() => Number)
  @IsNumber()
  @Min(0.0001)
  qty!: number;
}

export class CreateSaleReturnDto {
  @IsOptional()
  @IsString()
  clientRequestId?: string;

  @IsOptional()
  @IsUUID()
  originalSaleCashSessionId?: string;

  @IsOptional()
  @IsUUID()
  operationCashSessionId?: string;

  @IsOptional()
  @IsISO8601()
  operationOccurredAt?: string;

  @IsOptional()
  @IsString()
  reason?: string;

  @IsOptional()
  @Type(() => Boolean)
  @IsBoolean()
  restoreInventory?: boolean;

  @IsOptional()
  @IsArray()
  @ValidateNested({ each: true })
  @Type(() => CreateSaleReturnItemDto)
  items?: CreateSaleReturnItemDto[];
}

export class AddCreditPaymentDto {
  @IsOptional()
  @IsString()
  operationId?: string;

  @IsOptional()
  @IsUUID()
  operationCashSessionId?: string;

  @IsOptional()
  @IsISO8601()
  paidAt?: string;

  @IsOptional()
  @Type(() => Number)
  @IsNumber()
  @Min(0)
  cashAmount?: number;

  @IsOptional()
  @Type(() => Number)
  @IsNumber()
  @Min(0)
  transferAmount?: number;

  @IsOptional()
  @IsString()
  note?: string;
}
