import { Type } from 'class-transformer';
import { IsArray, IsBoolean, IsIn, IsNotEmpty, IsNumber, IsOptional, IsString, IsUUID, Min, ValidateNested } from 'class-validator';

export class CreateCotizacionItemDto {
  @IsOptional()
  @IsBoolean()
  manualUnitPriceOverride?: boolean;

  @IsOptional()
  @IsUUID()
  productId?: string;

  @IsOptional()
  @IsIn(['LOCAL', 'FULLPOS', 'FULLPOS_DIRECT'])
  productSource?: 'LOCAL' | 'FULLPOS' | 'FULLPOS_DIRECT';

  @IsOptional()
  @IsString()
  sourceProductId?: string;

  @IsOptional()
  @IsString()
  productName?: string;

  @IsOptional()
  @IsString()
  productImageSnapshot?: string;

  @Type(() => Number)
  @IsNumber()
  @Min(0.0001)
  qty!: number;

  @Type(() => Number)
  @IsNumber()
  @Min(0)
  unitPrice!: number;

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
  @IsIn(['FIXED_PRICE', 'PERCENT_DISCOUNT'])
  appliedPricingRuleMode?: 'FIXED_PRICE' | 'PERCENT_DISCOUNT';

  @IsOptional()
  @Type(() => Number)
  @IsNumber()
  @Min(0)
  costUnitSnapshot?: number;

  @IsOptional()
  @IsIn(['INHERIT', 'TAXABLE', 'EXEMPT'])
  taxTreatment?: 'INHERIT' | 'TAXABLE' | 'EXEMPT';

  @IsOptional()
  @Type(() => Number)
  @IsNumber()
  @Min(0)
  taxRate?: number;

  @IsOptional()
  @IsIn(['NO_TAX', 'TAX_ADDED', 'TAX_INCLUDED'])
  taxPriceMode?: 'NO_TAX' | 'TAX_ADDED' | 'TAX_INCLUDED';
}

export class CreateCotizacionDto {
  @IsOptional()
  @IsUUID()
  customerId?: string;

  @IsString()
  @IsNotEmpty()
  customerName!: string;

  @IsString()
  @IsNotEmpty()
  customerPhone!: string;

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
  @IsBoolean()
  priceListManualOverride?: boolean;

  @IsOptional()
  @IsBoolean()
  includeItbis?: boolean;

  @IsOptional()
  @Type(() => Number)
  @IsNumber()
  @Min(0)
  itbisRate?: number;

  @IsOptional()
  @Type(() => Number)
  @IsNumber()
  @Min(0)
  globalDiscountAmount?: number;

  @IsArray()
  @ValidateNested({ each: true })
  @Type(() => CreateCotizacionItemDto)
  items!: CreateCotizacionItemDto[];
}
