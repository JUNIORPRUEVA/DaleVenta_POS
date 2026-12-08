import { LicenseEntitlementsService } from "../license/plans/license-entitlements.service";
import {
  BadRequestException,
  ConflictException,
  ForbiddenException,
  Injectable,
  Logger,
  NotFoundException,
  Optional,
} from "@nestjs/common";
import { ConfigService } from "@nestjs/config";
import { AnnulProductDto } from './dto/product-lifecycle.dto';
import {
  InventoryMovementType,
  Prisma,
  Product,
  ProductItemType,
} from "@prisma/client";
import { createHash } from "node:crypto";
import { PrismaService } from "../prisma/prisma.service";
import { requireTenant, type TenantUser } from "../auth/tenant-context";
import { LicenseService } from "../license/license.service";
import { CatalogProductsService } from "./catalog-products.service";
import { AdjustProductStockDto } from "./dto/adjust-product-stock.dto";
import { CreateProductDto } from "./dto/create-product.dto";
import {
  ProductSourceResolver,
  type ProductSource,
} from "./product-source.resolver";
import { UpdateProductDto } from "./dto/update-product.dto";
import { ProductsQueryDto } from "./dto/products-query.dto";
import {
  DEFAULT_UNIT_OF_MEASURE,
  DEFAULT_UNIT_OF_MEASURE_ID,
  validateQuantityForUnit,
  type UnitOfMeasureSnapshot,
} from "./unit-of-measure.util";
import { InventoryMutationService } from "../inventory/inventory-mutation.service";
import { UsageTelemetryService } from "../usage-telemetry/usage-telemetry.service";
import {
  normalizePagePagination,
  toPageResult,
} from "../common/pagination/page-pagination";

type ResolvedProductWarehouse = { id: string; name: string; code: string };
const PRODUCT_HAS_HISTORY_CODE = "PRODUCT_HAS_HISTORY";
const PRODUCT_CLASSIFICATION_PROTECTED_MESSAGE =
  "No se puede cambiar el tipo de articulo de un producto con stock o historial.";
const PRODUCT_INVENTORY_TRANSACTION_OPTIONS = {
  maxWait: 10000,
  timeout: 30000,
} as const;

@Injectable()
export class ProductsService {
  private readonly logger = new Logger(ProductsService.name);
  private readonly publicBaseUrl: string;
  private readonly allowLocalFallback: boolean;

  constructor(
    private readonly prisma: PrismaService,
    private readonly catalogProducts: CatalogProductsService,
    private readonly productSourceResolver: ProductSourceResolver,
    private readonly config: ConfigService,
    private readonly licenses: LicenseService,
    @Optional()
    private readonly inventoryMutations?: InventoryMutationService,
    @Optional()
    private readonly telemetry?: UsageTelemetryService,
  ) {
    const base =
      this.config.get<string>("PUBLIC_BASE_URL") ??
      this.config.get<string>("API_BASE_URL") ??
      "";
    this.publicBaseUrl = this.normalizePublicBaseUrl(base);

    const rawFallback = (
      this.config.get<string>("PRODUCTS_ALLOW_LOCAL_FALLBACK") ?? ""
    )
      .trim()
      .toLowerCase();
    this.allowLocalFallback =
      rawFallback === "1" || rawFallback === "true" || rawFallback === "yes";
  }

  async isReadOnly(user: TenantUser) {
    const companyId = requireTenant(user);
    return (await this.productSourceResolver.resolveForCompany(companyId))
      .readOnly;
  }

  async getSource(user: TenantUser): Promise<ProductSource> {
    const companyId = requireTenant(user);
    return (await this.productSourceResolver.resolveForCompany(companyId))
      .source;
  }

  async sourceInfo(user: TenantUser) {
    const companyId = requireTenant(user);
    const context =
      await this.productSourceResolver.resolveForCompany(companyId);
    return {
      source: context.source,
      readOnly: context.readOnly,
      capabilities: {
        supportsDecimalStock: context.supportsDecimalStock,
        supportsNativeUom: context.supportsNativeUom,
        supportsProductCreate: context.supportsProductCreate,
        supportsProductEdit: context.supportsProductEdit,
        supportsStockAdjustment: context.supportsStockAdjustment,
      },
      resolution: context.resolution,
    };
  }

  private async assertWritable(companyId: string) {
    const context =
      await this.productSourceResolver.resolveForCompany(companyId);
    if (context.readOnly) {
      throw new ConflictException(
        "Productos en modo solo-lectura: fuente FULLPOS. Las escrituras, stock decimal y UoM de FULLPOS quedan bloqueadas hasta validar soporte writable en staging.",
      );
    }
    return context;
  }

  private inventoryMutationService() {
    return this.inventoryMutations ?? new InventoryMutationService(this.prisma);
  }

  private async resolveInventoryWarehouse(
    tx: Prisma.TransactionClient,
    companyId: string,
    requestedWarehouseId?: string | null,
    options: { rejectAmbiguousGlobal?: boolean } = {},
  ): Promise<ResolvedProductWarehouse> {
    if (requestedWarehouseId) {
      const warehouse = await tx.warehouse.findFirst({
        where: { id: requestedWarehouseId, companyId, isActive: true },
        select: { id: true, name: true, code: true },
      });
      if (!warehouse) {
        throw new BadRequestException("Almacen activo no encontrado.");
      }
      return warehouse;
    }

    const activeWarehouses = await tx.warehouse.findMany({
      where: { companyId, isActive: true },
      orderBy: { createdAt: "asc" },
      take: 2,
      select: { id: true, name: true, code: true, isDefault: true },
    });

    if (options.rejectAmbiguousGlobal && activeWarehouses.length > 1) {
      const company = await tx.company.findUnique({
        where: { id: companyId },
        select: { multiWarehouseEnabled: true },
      });
      if (company?.multiWarehouseEnabled !== true) {
        const defaultWarehouse = activeWarehouses.find(
          (warehouse) => warehouse.isDefault,
        );
        if (defaultWarehouse) {
          return {
            id: defaultWarehouse.id,
            name: defaultWarehouse.name,
            code: defaultWarehouse.code,
          };
        }
      }
      throw new BadRequestException(
        "Ajuste de stock ambiguo: selecciona un almacen para companias multi-almacen.",
      );
    }

    const defaultWarehouse = await tx.warehouse.findFirst({
      where: { companyId, isDefault: true, isActive: true },
      orderBy: { createdAt: "asc" },
      select: { id: true, name: true, code: true },
    });
    if (defaultWarehouse) return defaultWarehouse;

    if (activeWarehouses.length === 1) {
      const [warehouse] = activeWarehouses;
      return { id: warehouse.id, name: warehouse.name, code: warehouse.code };
    }

    throw new BadRequestException(
      activeWarehouses.length === 0
        ? "No hay almacenes activos para mutar inventario."
        : "Hay multiples almacenes activos; selecciona un almacen.",
    );
  }

  private async ensureZeroWarehouseStock(
    tx: Prisma.TransactionClient,
    companyId: string,
    warehouseId: string,
    productId: string,
  ) {
    await tx.warehouseStock.upsert({
      where: {
        companyId_warehouseId_productId: { companyId, warehouseId, productId },
      },
      create: {
        companyId,
        warehouseId,
        productId,
        quantity: new Prisma.Decimal(0),
      },
      update: {},
    });
  }

  private async normalizeProductFiscalInput(
    tx: Prisma.TransactionClient,
    companyId: string,
    dto: CreateProductDto | UpdateProductDto,
  ) {
    const treatment =
      dto.taxTreatment == null || String(dto.taxTreatment).trim() === ""
        ? undefined
        : dto.taxTreatment;
    const rawTaxRate = dto.taxRate;
    const hasTaxRate = rawTaxRate !== undefined && rawTaxRate !== null;
    const taxPriceMode =
      dto.taxPriceMode == null || String(dto.taxPriceMode).trim() === ""
        ? undefined
        : dto.taxPriceMode;

    if (treatment === undefined) {
      return {
        taxRate: hasTaxRate ? new Prisma.Decimal(rawTaxRate) : undefined,
        taxPriceMode,
      };
    }

    if (treatment === "INHERIT") {
      return {
        taxTreatment: "INHERIT" as const,
        taxRate: null,
        taxPriceMode: null,
      };
    }

    if (treatment === "EXEMPT") {
      return {
        taxTreatment: "EXEMPT" as const,
        taxRate: null,
        taxPriceMode: null,
      };
    }

    if (!hasTaxRate || rawTaxRate <= 0) {
      throw new BadRequestException(
        "Selecciona un impuesto activo para productos gravados",
      );
    }

    const rate = new Prisma.Decimal(rawTaxRate);
    const activeTax = await tx.tax.findFirst({
      where: { companyId, isActive: true, rate },
      select: { id: true },
    });
    if (!activeTax) {
      throw new BadRequestException(
        "El impuesto seleccionado no pertenece a esta empresa",
      );
    }

    return {
      taxTreatment: "TAXABLE" as const,
      taxRate: rate,
      taxPriceMode: taxPriceMode ?? null,
    };
  }

  private normalizeProductClassification(
    dto: Pick<
      CreateProductDto | UpdateProductDto,
      "itemType" | "trackInventory"
    >,
    current?: Pick<Product, "itemType" | "trackInventory"> | null,
  ) {
    const rawItemType =
      dto.itemType === undefined || dto.itemType === null
        ? undefined
        : `${dto.itemType}`.trim().toUpperCase();
    const itemType =
      rawItemType === undefined || rawItemType === ""
        ? (current?.itemType ?? ProductItemType.PRODUCT)
        : rawItemType === ProductItemType.SERVICE
          ? ProductItemType.SERVICE
          : ProductItemType.PRODUCT;
    const trackInventory =
      itemType === ProductItemType.SERVICE
        ? false
        : (dto.trackInventory ?? current?.trackInventory ?? true);
    return { itemType, trackInventory };
  }

  private isInventoryTrackedClassification(input: {
    itemType: ProductItemType | string;
    trackInventory: boolean;
  }) {
    return (
      input.itemType === ProductItemType.PRODUCT &&
      input.trackInventory === true
    );
  }

  private async companyInventoryEnabled(
    tx: Prisma.TransactionClient | PrismaService,
    companyId: string,
  ) {
    const companyApi = (tx as any).company;
    if (!companyApi?.findUnique) {
      return true;
    }
    const company = await companyApi.findUnique({
      where: { id: companyId },
      select: { inventoryEnabled: true },
    });
    return company?.inventoryEnabled !== false;
  }

  private async productClassificationProtectionCounts(
    tx: Prisma.TransactionClient,
    companyId: string,
    productId: string,
  ) {
    const [
      product,
      nonZeroWarehouseStocks,
      inventoryMovements,
      saleItems,
      purchaseOrderItems,
      warehouseTransferItems,
    ] = await Promise.all([
      tx.product.findFirst({
        where: { id: productId, companyId },
        select: { stock: true },
      }),
      tx.warehouseStock.count({
        where: {
          companyId,
          productId,
          quantity: { not: new Prisma.Decimal(0) },
        },
      }),
      tx.inventoryMovement.count({ where: { companyId, productId } }),
      tx.saleItem.count({ where: { productId, sale: { companyId } } }),
      tx.purchaseOrderItem.count({
        where: { productId, purchaseOrder: { companyId } },
      }),
      tx.warehouseTransferItem.count({ where: { companyId, productId } }),
    ]);
    return {
      productStock: new Prisma.Decimal(product?.stock ?? 0).abs().gt(0) ? 1 : 0,
      nonZeroWarehouseStocks,
      inventoryMovements,
      saleItems,
      purchaseOrderItems,
      warehouseTransferItems,
    };
  }

  private async assertProductClassificationCanChange(
    tx: Prisma.TransactionClient,
    companyId: string,
    productId: string,
  ) {
    const counts = await this.productClassificationProtectionCounts(
      tx,
      companyId,
      productId,
    );
    if (this.hasProtectedProductHistory(counts)) {
      throw new BadRequestException({
        code: PRODUCT_HAS_HISTORY_CODE,
        message: PRODUCT_CLASSIFICATION_PROTECTED_MESSAGE,
        details: counts,
      });
    }
  }

  private async resolveUnitOfMeasure(
    tx: Prisma.TransactionClient,
    companyId: string,
    unitOfMeasureId?: string | null,
  ): Promise<UnitOfMeasureSnapshot & { id: string }> {
    const measurementUnitsEnabled = await this.measurementUnitsEnabled(
      tx,
      companyId,
    );
    const id = (
      measurementUnitsEnabled
        ? (unitOfMeasureId ?? DEFAULT_UNIT_OF_MEASURE_ID)
        : DEFAULT_UNIT_OF_MEASURE_ID
    ).trim();
    if (id !== DEFAULT_UNIT_OF_MEASURE_ID) {
      await new LicenseEntitlementsService(this.prisma).assertFeatureAllowed(companyId, 'uom', tx);
    }
    if (!id) {
      throw new BadRequestException("Unidad de medida inválida.");
    }

    if (!(tx as any).unitOfMeasure?.findFirst) {
      if (id === DEFAULT_UNIT_OF_MEASURE_ID) {
        return {
          id: DEFAULT_UNIT_OF_MEASURE_ID,
          ...DEFAULT_UNIT_OF_MEASURE,
        };
      }
      throw new BadRequestException(
        "La unidad de medida no pertenece a esta empresa.",
      );
    }

    const unit = await tx.unitOfMeasure.findFirst({
      where: {
        id,
        active: true,
        OR: [{ companyId: null }, { companyId }],
      },
      select: {
        id: true,
        code: true,
        name: true,
        symbol: true,
        allowDecimals: true,
        precision: true,
      },
    });

    if (!unit) {
      throw new BadRequestException(
        "La unidad de medida no pertenece a esta empresa.",
      );
    }

    return unit;
  }

  private async measurementUnitsEnabled(
    tx: Prisma.TransactionClient | PrismaService,
    companyId: string,
  ) {
    const companyApi = (tx as any).company;
    if (!companyApi?.findUnique) {
      return true;
    }
    const company = await companyApi.findUnique({
      where: { id: companyId },
      select: { measurementUnitsEnabled: true },
    });
    return company?.measurementUnitsEnabled === true;
  }

  private mapUnitOfMeasure(unit: any) {
    const source = unit ?? {
      id: DEFAULT_UNIT_OF_MEASURE_ID,
      category: "COUNT",
      ...DEFAULT_UNIT_OF_MEASURE,
    };
    return {
      id: source.id ?? DEFAULT_UNIT_OF_MEASURE_ID,
      code: source.code ?? DEFAULT_UNIT_OF_MEASURE.code,
      name: source.name ?? DEFAULT_UNIT_OF_MEASURE.name,
      symbol: source.symbol ?? DEFAULT_UNIT_OF_MEASURE.symbol,
      category: source.category ?? "COUNT",
      allowDecimals:
        source.allowDecimals ?? DEFAULT_UNIT_OF_MEASURE.allowDecimals,
      precision: source.precision ?? DEFAULT_UNIT_OF_MEASURE.precision,
    };
  }

  async listUnitOfMeasures(user: TenantUser) {
    const companyId = requireTenant(user);
    if (!(await this.measurementUnitsEnabled(this.prisma, companyId))) {
      return [this.mapUnitOfMeasure(null)];
    }
    if (!(this.prisma as any).unitOfMeasure?.findMany) {
      return [this.mapUnitOfMeasure(null)];
    }
    const rows = await this.prisma.unitOfMeasure.findMany({
      where: {
        active: true,
        OR: [{ companyId: null }, { companyId }],
      },
      orderBy: [{ companyId: "asc" }, { category: "asc" }, { name: "asc" }],
      select: {
        id: true,
        code: true,
        name: true,
        symbol: true,
        category: true,
        allowDecimals: true,
        precision: true,
      },
    });
    if (rows.length === 0) return [this.mapUnitOfMeasure(null)];
    return rows.map((row) => this.mapUnitOfMeasure(row));
  }

  private normalizeProductCode(dto: {
    codigo?: string;
    code?: string;
    sku?: string;
    barcode?: string;
  }): string | null {
    const raw = dto.codigo ?? dto.code ?? dto.sku ?? dto.barcode;
    const value = raw?.trim().replace(/\s+/g, " ");
    return value && value.length > 0 ? value : null;
  }

  private normalizeProductCodeForLookup(code?: string | null): string | null {
    const value = (code ?? "").trim().replace(/\s+/g, " ");
    return value ? value.toLowerCase() : null;
  }

  private hasProductCodeInput(dto: {
    codigo?: string;
    code?: string;
    sku?: string;
    barcode?: string;
  }): boolean {
    return (
      dto.codigo !== undefined ||
      dto.code !== undefined ||
      dto.sku !== undefined ||
      dto.barcode !== undefined
    );
  }

  private isSchemaMismatch(error: unknown) {
    if (error instanceof Prisma.PrismaClientKnownRequestError) {
      return error.code === "P2021" || error.code === "P2022";
    }

    if (typeof error === "object" && error !== null) {
      const value = error as { code?: unknown; message?: unknown };
      const code = typeof value.code === "string" ? value.code : "";
      const message = typeof value.message === "string" ? value.message : "";
      return (
        code === "P2021" ||
        code === "P2022" ||
        message.includes("does not exist in the current database") ||
        message.toLowerCase().includes("column")
      );
    }

    return false;
  }

  private isUniqueConstraint(error: unknown) {
    return (
      error instanceof Prisma.PrismaClientKnownRequestError &&
      error.code === "P2002"
    );
  }

  private operationProductId(companyId: string, operationId?: string | null) {
    const cleanOperationId = (operationId ?? "").trim();
    if (!cleanOperationId) return null;
    if (
      /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(
        cleanOperationId,
      )
    ) {
      return cleanOperationId;
    }
    const digest = createHash("sha256")
      .update(`${companyId}:${cleanOperationId}`)
      .digest("hex");
    return [
      digest.substring(0, 8),
      digest.substring(8, 12),
      `4${digest.substring(13, 16)}`,
      `8${digest.substring(17, 20)}`,
      digest.substring(20, 32),
    ].join("-");
  }

  private logProductSave(params: {
    action: "create" | "update";
    decision: string;
    companyId: string;
    productId?: string | null;
    normalizedCode?: string | null;
    operationId?: string | null;
    result?: string;
  }) {
    this.logger.log(
      `product-save action=${params.action} decision=${params.decision} companyId=${params.companyId} productId=${params.productId ?? ""} normalizedCode=${params.normalizedCode ?? ""} operationId=${params.operationId ?? ""} result=${params.result ?? ""}`,
    );
  }

  private async findByNormalizedCode(
    tx: Prisma.TransactionClient,
    companyId: string,
    normalizedCode: string,
  ) {
    const candidates = await tx.product.findMany({
      where: {
        companyId,
        codigo: { not: null },
      },
    });
    return (
      candidates.find(
        (product) =>
          this.normalizeProductCodeForLookup((product as any).codigo) ===
          normalizedCode,
      ) ?? null
    );
  }

  private normalizeTextKey(value?: string | null) {
    return (value ?? "").trim().replace(/\s+/g, " ").toLowerCase();
  }

  private hasEmptyProductCode(product: Product) {
    return this.normalizeProductCodeForLookup((product as any).codigo) === null;
  }

  private productIdentityWhere(
    companyId: string,
    data: {
      nombre?: string | null;
      categoria?: string | null;
      precio?: Prisma.Decimal | number | string | null;
      costo?: Prisma.Decimal | number | string | null;
      stock?: Prisma.Decimal | number | string | null;
      unitOfMeasureId?: string | null;
    },
  ) {
    return {
      companyId,
      nombre: { equals: data.nombre ?? "", mode: "insensitive" as const },
      categoria: {
        equals: data.categoria ?? "",
        mode: "insensitive" as const,
      },
      precio: new Prisma.Decimal(data.precio ?? 0),
      costo: new Prisma.Decimal(data.costo ?? 0),
      stock: new Prisma.Decimal(data.stock ?? 0),
      unitOfMeasureId: data.unitOfMeasureId ?? DEFAULT_UNIT_OF_MEASURE_ID,
    };
  }


  private productHasHistoryConflict(details?: Record<string, number>) {
    return new ConflictException({
      code: PRODUCT_HAS_HISTORY_CODE,
      message:
        "Este producto tiene historial y no puede eliminarse definitivamente.",
      canArchive: true,
      details,
    });
  }

  private normalizeNullableText(value?: string | null) {
    const clean = (value ?? "").trim();
    return clean.length === 0 ? null : clean;
  }

  private decimalEquals(
    left?: Prisma.Decimal | number | string | null,
    right?: Prisma.Decimal | number | string | null,
  ) {
    return new Prisma.Decimal(left ?? 0).equals(new Prisma.Decimal(right ?? 0));
  }

  private productCreateReplayMatches(existing: Product, dto: CreateProductDto) {
    if (existing.createPayloadHash) {
      return existing.createPayloadHash === this.productCreatePayloadHash(dto);
    }
    const normalizedCode = this.normalizeProductCode(dto) ?? null;
    const expectedItemType = dto.itemType ?? ProductItemType.PRODUCT;
    const expectedTrackInventory =
      dto.trackInventory ??
      (expectedItemType === ProductItemType.SERVICE ? false : undefined);
    const trackInventoryMatches =
      expectedTrackInventory === undefined ||
      (existing.trackInventory ?? true) === expectedTrackInventory;
    return (
      this.normalizeTextKey(existing.nombre) ===
        this.normalizeTextKey(dto.nombre) &&
      this.normalizeTextKey(existing.categoria) ===
        this.normalizeTextKey(dto.categoria) &&
      this.normalizeProductCodeForLookup((existing as any).codigo) ===
        this.normalizeProductCodeForLookup(normalizedCode) &&
      this.decimalEquals(existing.precio, dto.precio) &&
      this.decimalEquals(existing.costo, dto.costo) &&
      (existing.unitOfMeasureId ?? DEFAULT_UNIT_OF_MEASURE_ID) ===
        (dto.unitOfMeasureId ?? DEFAULT_UNIT_OF_MEASURE_ID) &&
      (existing.itemType ?? ProductItemType.PRODUCT) === expectedItemType &&
      trackInventoryMatches
    );
  }

  private productCreateReplayMismatch(operationId?: string | null) {
    return new ConflictException({
      code: "PRODUCT_IDEMPOTENCY_PAYLOAD_MISMATCH",
      message:
        "Esta operacion de producto ya fue aplicada con datos distintos.",
      operationId: this.normalizeNullableText(operationId),
    });
  }

  private productCreatePayloadHash(dto: CreateProductDto) {
    return createHash("sha256").update(JSON.stringify({
      nombre: dto.nombre,
      codigo: this.normalizeProductCode(dto) ?? null,
      categoria: dto.categoria,
      precio: new Prisma.Decimal(dto.precio).toString(),
      costo: new Prisma.Decimal(dto.costo).toString(),
      stock: new Prisma.Decimal(dto.stock ?? 0).toString(),
      warehouseId: this.normalizeNullableText(dto.warehouseId),
      unitOfMeasureId: dto.unitOfMeasureId ?? DEFAULT_UNIT_OF_MEASURE_ID,
      itemType: dto.itemType ?? ProductItemType.PRODUCT,
      trackInventory: dto.trackInventory ?? dto.itemType !== "SERVICE",
      taxTreatment: dto.taxTreatment ?? "INHERIT",
      taxRate: dto.taxRate == null ? null : new Prisma.Decimal(dto.taxRate).toString(),
      taxPriceMode: dto.taxPriceMode ?? null,
      fotoUrl: dto.fotoUrl ?? null,
      imageKey: dto.imageKey ?? null,
      storageProvider: dto.storageProvider ?? null,
      imageMimeType: dto.imageMimeType ?? null,
      imageOriginalFileName: dto.imageOriginalFileName ?? null,
    })).digest("hex");
  }

  private async lockOfflineOperation(tx: Prisma.TransactionClient, companyId: string, type: string, operationId: string) {
    await tx.$executeRaw`SELECT pg_advisory_xact_lock(hashtext(${companyId}), hashtext(${`${type}:${operationId}`}))`;
  }

  private async protectedProductReferenceCounts(
    tx: Prisma.TransactionClient | PrismaService,
    companyId: string,
    productId: string,
  ) {
    const [
      inventoryMovements,
      warehouseTransferItems,
      saleItems,
      cotizacionItems,
      purchaseOrderItems,
      purchaseReceiptItems,
      priceRules,
      websiteOverrides,
    ] = await Promise.all([
      tx.inventoryMovement.count({ where: { companyId, productId } }),
      tx.warehouseTransferItem.count({ where: { companyId, productId } }),
      tx.saleItem.count({
        where: { productId, sale: { companyId } },
      }),
      tx.cotizacionItem.count({
        where: { productId, cotizacion: { companyId } },
      }),
      tx.purchaseOrderItem.count({
        where: { productId, purchaseOrder: { companyId } },
      }),
      tx.purchaseReceiptItem.count({
        where: {
          orderItem: {
            productId,
            purchaseOrder: { companyId },
          },
        },
      }),
      tx.priceListProductRule.count({ where: { companyId, productId } }),
      // Product ownership was established before counting this global-ID link.
      tx.websiteProductOverride.count({ where: { productId } }),
    ]);
    return {
      inventoryMovements,
      warehouseTransferItems,
      saleItems,
      cotizacionItems,
      purchaseOrderItems,
      purchaseReceiptItems,
      priceRules,
      websiteOverrides,
    };
  }

  private hasProtectedProductHistory(counts: Record<string, number>) {
    return Object.values(counts).some((count) => count > 0);
  }

  private async findEquivalentProducts(
    tx: Prisma.TransactionClient,
    companyId: string,
    data: {
      nombre?: string | null;
      categoria?: string | null;
      precio?: Prisma.Decimal | number | string | null;
      costo?: Prisma.Decimal | number | string | null;
      stock?: Prisma.Decimal | number | string | null;
      unitOfMeasureId?: string | null;
    },
    excludeId?: string,
  ) {
    const candidates = await tx.product.findMany({
      where: this.productIdentityWhere(companyId, data),
    });
    return candidates.filter(
      (product) =>
        product.id !== excludeId &&
        this.normalizeTextKey(product.nombre) ===
          this.normalizeTextKey(data.nombre) &&
        this.normalizeTextKey(product.categoria) ===
          this.normalizeTextKey(data.categoria),
    );
  }

  private archivedIdentityConflict(product:Product) {
    return new ConflictException({code:'PRODUCT_ARCHIVED_EXISTS',
      message:product.annulledAt?'Este código o producto pertenece a un alta anulada. Conserva su identidad y utiliza otro código.':
        'Este producto ya existe en Archivados. Puedes restaurarlo.',
      productId:product.id,canRestore:!product.annulledAt,canArchive:false});
  }

  private recordLifecycle(tx:Prisma.TransactionClient,user:TenantUser,id:string,action:string,
    details:Prisma.InputJsonObject={},operationId?:string){
    return tx.productLifecycleEvent.create({data:{companyId:requireTenant(user),productId:id,
      actorUserId:user.id,action,details,operationId}});
  }

  private async pruneSafeDuplicateProducts(
    tx: Prisma.TransactionClient,
    companyId: string,
    canonical: Product,
  ) {
    const duplicates = await this.findEquivalentProducts(
      tx,
      companyId,
      canonical,
      canonical.id,
    );
    // Creation/editing never deletes another identity as a side effect.
    return { deleted: 0, skipped: duplicates.length };
  }

  private async productResponse(
    tx: Prisma.TransactionClient | PrismaService,
    companyId: string,
    productId: string,
  ) {
    let product: any = null;
    try {
      product = await tx.product.findFirst({
        where: { id: productId, companyId },
        select: this.catalogProductSelect(),
      });
    } catch (error) {
      if (!this.isSchemaMismatch(error)) throw error;
      product = await tx.product.findFirst({
        where: { id: productId, companyId },
        select: this.legacyCatalogProductSelect(),
      });
    }
    if (!product) {
      throw new NotFoundException("Producto no encontrado");
    }
    return this.mapProduct(product as any);
  }

  private async enqueueProductTelemetry(
    tx: Prisma.TransactionClient,
    input: {
      companyId: string;
      actorUserId?: string | null;
      eventType: string;
      productId: string;
      metadata?: Record<string, unknown>;
    },
  ) {
    await this.telemetry?.enqueueBusinessEvent(tx, {
      companyId: input.companyId,
      actorUserId: input.actorUserId ?? null,
      eventType: input.eventType,
      entityType: "product",
      entityId: input.productId,
      feature: "PRODUCTS",
      metadata: input.metadata,
    });
  }

  async create(user: TenantUser, dto: CreateProductDto): Promise<any> {
    const companyId = requireTenant(user);
    await this.assertWritable(companyId);
    const operationProductIdForRecovery = this.operationProductId(
      companyId,
      dto.operationId,
    );

    try {
      return await this.prisma.$transaction(async (tx) => {
        const normalizedCodeForLookup = this.normalizeProductCodeForLookup(
          this.normalizeProductCode(dto),
        );
        const operationProductId = this.operationProductId(
          companyId,
          dto.operationId,
        );
        if (operationProductId) {
          await this.lockOfflineOperation(tx, companyId, "product.create", operationProductId);
          const removed=await tx.productLifecycleEvent.findFirst({where:{companyId,productId:operationProductId,action:'PRODUCT_DELETED'}});
          if(removed)throw new ConflictException({code:'PRODUCT_REMOVED',message:'Este alta ya fue eliminada. No se volvió a crear el producto.'});
          const existingOperationProduct = await tx.product.findFirst({
            where: { id: operationProductId, companyId },
          });
          if (existingOperationProduct) {
            if(existingOperationProduct.archivedAt) throw this.archivedIdentityConflict(existingOperationProduct);
            if (
              !this.productCreateReplayMatches(existingOperationProduct, dto)
            ) {
              this.logProductSave({
                action: "create",
                decision: "reject-operation-payload-mismatch",
                companyId,
                productId: existingOperationProduct.id,
                normalizedCode: normalizedCodeForLookup,
                operationId: dto.operationId,
                result: "conflict",
              });
              throw this.productCreateReplayMismatch(dto.operationId);
            }
            this.logProductSave({
              action: "create",
              decision: "idempotent-return-existing",
              companyId,
              productId: existingOperationProduct.id,
              normalizedCode: normalizedCodeForLookup,
              operationId: dto.operationId,
              result: "existing",
            });
            return this.productResponse(
              tx,
              companyId,
              existingOperationProduct.id,
            );
          }
        }

        if (normalizedCodeForLookup) {
          const existingByCode = await this.findByNormalizedCode(
            tx,
            companyId,
            normalizedCodeForLookup,
          );
          if (existingByCode) {
            if(existingByCode.archivedAt) throw this.archivedIdentityConflict(existingByCode);
            this.logProductSave({
              action: "create",
              decision: "reject-duplicate-code",
              companyId,
              productId: existingByCode.id,
              normalizedCode: normalizedCodeForLookup,
              operationId: dto.operationId,
              result: "conflict",
            });
            throw new ConflictException(
              "Ya existe un producto con ese código en esta empresa",
            );
          }
        }

        const imageKey = this.extractR2Key(dto.imageKey ?? dto.fotoUrl);
        this.assertImageKeyBelongsToTenant(imageKey, companyId);
        const normalizedImagePath = imageKey
          ? this.buildObjectMediaUrl(imageKey)
          : this.normalizeImagePathForStorage(dto.fotoUrl);
        const fiscalData = await this.normalizeProductFiscalInput(
          tx,
          companyId,
          dto,
        );
        const unitOfMeasure = await this.resolveUnitOfMeasure(
          tx,
          companyId,
          dto.unitOfMeasureId,
        );
        const inventoryEnabled = await this.companyInventoryEnabled(
          tx,
          companyId,
        );
        const requestedClassification =
          this.normalizeProductClassification(dto);
        const classification = inventoryEnabled
          ? requestedClassification
          : {
              ...requestedClassification,
              trackInventory: false,
            };
        const classificationTracksPhysicalInventory =
          this.isInventoryTrackedClassification(classification);
        const tracksPhysicalInventory =
          inventoryEnabled && classificationTracksPhysicalInventory;
        const requestedInitialStock = new Prisma.Decimal(dto.stock ?? 0);
        const initialStock = tracksPhysicalInventory
          ? requestedInitialStock
          : new Prisma.Decimal(0);
        validateQuantityForUnit({
          quantity: requestedInitialStock,
          unit: unitOfMeasure,
          label: "stock del producto",
          allowZero: true,
        });
        if (
          inventoryEnabled &&
          !tracksPhysicalInventory &&
          requestedInitialStock.gt(0)
        ) {
          throw new BadRequestException(
            "El stock inicial solo aplica a productos con inventario.",
          );
        }
        const data = {
          id: operationProductId ?? undefined,
          nombre: dto.nombre,
          codigo: this.normalizeProductCode(dto),
          categoria: dto.categoria,
          precio: new Prisma.Decimal(dto.precio),
          costo: new Prisma.Decimal(dto.costo),
          stock: new Prisma.Decimal(0),
          itemType: classification.itemType,
          trackInventory: classification.trackInventory,
          unitOfMeasureId: unitOfMeasure.id,
          ...fiscalData,
          imagen: normalizedImagePath,
          imageStorageProvider: imageKey ? "r2" : undefined,
          imageKey: imageKey ?? undefined,
          imageMimeType: imageKey
            ? dto.imageMimeType?.trim() || undefined
            : undefined,
          imageOriginalFileName: imageKey
            ? dto.imageOriginalFileName?.trim() || undefined
            : undefined,
          imageUpdatedAt: imageKey ? new Date() : undefined,
          companyId,
          createPayloadHash: operationProductId ? this.productCreatePayloadHash(dto) : undefined,
        };

        if (dto.fotoUrl !== normalizedImagePath) {
          this.logger.log(
            `normalize create image path: "${dto.fotoUrl ?? ""}" -> "${normalizedImagePath ?? ""}"`,
          );
        }

        const equivalentProducts = await this.findEquivalentProducts(
          tx,
          companyId,
          { ...data, stock: initialStock },
        );
        const archivedEquivalent=equivalentProducts.find(product=>product.archivedAt);
        if(archivedEquivalent) throw this.archivedIdentityConflict(archivedEquivalent);
        const reusableEquivalent = equivalentProducts.find((product) => {
          const productCode = this.normalizeProductCodeForLookup(
            (product as any).codigo,
          );
          return (
            productCode === null || productCode === normalizedCodeForLookup
          );
        });
        if (reusableEquivalent && !operationProductId) {
          const updateData = { ...data };
          delete (updateData as { id?: string }).id;
          delete (updateData as { stock?: Prisma.Decimal }).stock;
          const product = await tx.product.update({
            where: { id: reusableEquivalent.id },
            data: updateData,
          });
          const prune = await this.pruneSafeDuplicateProducts(
            tx,
            companyId,
            product,
          );
          this.logProductSave({
            action: "create",
            decision: "reuse-equivalent-product",
            companyId,
            productId: product.id,
            normalizedCode: normalizedCodeForLookup,
            operationId: dto.operationId,
            result: `updated-existing deletedDuplicates=${prune.deleted} skippedDuplicates=${prune.skipped}`,
          });
          await this.enqueueProductTelemetry(tx, {
            companyId,
            actorUserId: user.id,
            eventType: "PRODUCT_UPDATED",
            productId: product.id,
            metadata: { reason: "reuse_equivalent_product" },
          });
          return this.productResponse(tx, companyId, product.id);
        }

        try {
          await this.licenses.assertCanCreateProductInTransaction(
            tx,
            companyId,
          );
          const product = await tx.product.create({ data });
          if (tracksPhysicalInventory) {
            const warehouse = await this.resolveInventoryWarehouse(
              tx,
              companyId,
              dto.warehouseId,
            );
            await this.ensureZeroWarehouseStock(
              tx,
              companyId,
              warehouse.id,
              product.id,
            );
            if (initialStock.gt(0)) {
              await this.inventoryMutationService().increaseStockInTransaction(
                tx,
                {
                  companyId,
                  productId: product.id,
                  warehouseId: warehouse.id,
                  quantity: initialStock,
                  type: InventoryMovementType.INITIAL_STOCK,
                  sourceType: "PRODUCT_CREATE",
                  sourceId: product.id,
                  reason: "PRODUCT_INITIAL_STOCK",
                  createdByUserId: user.id,
                },
              );
            }
          }
          this.logProductSave({
            action: "create",
            decision: operationProductId ? "upsert-idempotent" : "insert",
            companyId,
            productId: product.id,
            normalizedCode: normalizedCodeForLookup,
            operationId: dto.operationId,
            result: "created",
          });
          if (!operationProductId) await this.pruneSafeDuplicateProducts(tx, companyId, product);
          await this.enqueueProductTelemetry(tx, {
            companyId,
            actorUserId: user.id,
            eventType: "PRODUCT_CREATED",
            productId: product.id,
          });
          return this.productResponse(tx, companyId, product.id);
        } catch (error) {
          if (this.isUniqueConstraint(error)) {
            throw error;
          }
          if (!this.isSchemaMismatch(error)) throw error;
          await this.licenses.assertCanCreateProductInTransaction(
            tx,
            companyId,
          );
          const product = await tx.product.create({ data });
          if (tracksPhysicalInventory) {
            const warehouse = await this.resolveInventoryWarehouse(
              tx,
              companyId,
              dto.warehouseId,
            );
            await this.ensureZeroWarehouseStock(
              tx,
              companyId,
              warehouse.id,
              product.id,
            );
            if (initialStock.gt(0)) {
              await this.inventoryMutationService().increaseStockInTransaction(
                tx,
                {
                  companyId,
                  productId: product.id,
                  warehouseId: warehouse.id,
                  quantity: initialStock,
                  type: InventoryMovementType.INITIAL_STOCK,
                  sourceType: "PRODUCT_CREATE",
                  sourceId: product.id,
                  reason: "PRODUCT_INITIAL_STOCK",
                  createdByUserId: user.id,
                },
              );
            }
          }
          if (!operationProductId) await this.pruneSafeDuplicateProducts(tx, companyId, product);
          await this.enqueueProductTelemetry(tx, {
            companyId,
            actorUserId: user.id,
            eventType: "PRODUCT_CREATED",
            productId: product.id,
            metadata: { path: "schema_mismatch_fallback" },
          });
          return this.productResponse(tx, companyId, product.id);
        }
      }, PRODUCT_INVENTORY_TRANSACTION_OPTIONS);
    } catch (error) {
      if (this.isUniqueConstraint(error)) {
        if (operationProductIdForRecovery) {
          const existing = await this.prisma.product.findFirst({
            where: { id: operationProductIdForRecovery, companyId },
          });
          if (existing) {
            if (!this.productCreateReplayMatches(existing, dto)) {
              throw this.productCreateReplayMismatch(dto.operationId);
            }
            this.logProductSave({
              action: "create",
              decision: "idempotent-recovered-after-conflict",
              companyId,
              productId: existing.id,
              normalizedCode: this.normalizeProductCodeForLookup(
                this.normalizeProductCode(dto),
              ),
              operationId: dto.operationId,
              result: "existing",
            });
            return this.productResponse(this.prisma, companyId, existing.id);
          }
        }
        throw new ConflictException(
          "Ya existe un producto con ese código en esta empresa",
        );
      }
      throw error;
    }
  }

  /**
   * Categorias realmente existentes para la empresa autenticada.
   *
   * Necesario para poder filtrar por categoria en el SERVIDOR sin derivar los
   * chips del catalogo cargado: con paginacion, las categorias presentes fuera
   * de la pagina 1 no aparecerian en la UI.
   */
  async listCategories(
    user: TenantUser,
    query: { includeArchived?: string } = {},
  ): Promise<{ items: Array<{ name: string; count: number }>; total: number }> {
    const companyId = requireTenant(user);
    const includeArchived = query.includeArchived === "true";
    const sourceContext =
      await this.productSourceResolver.resolveForCompany(companyId);

    if (
      sourceContext.source === "FULLPOS" ||
      sourceContext.source === "FULLPOS_DIRECT"
    ) {
      try {
        const response = await this.catalogProducts.findAll({
          companyId,
          source: sourceContext.source,
          fullposCompanyId: sourceContext.fullposCompanyId,
        });
        // El catalogo FULLPOS ya excluye los productos inactivos, por lo que
        // no aplica el filtro de archivados en esta ruta.
        return this.tallyCategories(
          response.items.map((item) => ({
            name: item.categoria ?? item.categoriaNombre,
            count: 1,
          })),
        );
      } catch (error) {
        if (!this.allowLocalFallback) throw error;
        const message = error instanceof Error ? error.message : String(error);
        this.logger.warn(
          `FULLPOS categories failed; falling back to LOCAL because PRODUCTS_ALLOW_LOCAL_FALLBACK=true. error=${message}`,
        );
        // fall through to LOCAL
      }
    }

    try {
      const rows = await this.prisma.product.groupBy({
        by: ["categoria"],
        where: {
          companyId,
          ...(includeArchived ? {} : { archivedAt: null }),
        },
        _count: { _all: true },
      });
      return this.tallyCategories(
        rows.map((row) => ({
          name: row.categoria,
          count: (row as { _count?: { _all?: number } })._count?._all ?? 1,
        })),
      );
    } catch (error) {
      if (!this.isSchemaMismatch(error)) throw error;
      const rows = await this.prisma.product.groupBy({
        by: ["categoria"],
        where: { companyId },
        _count: { _all: true },
      });
      return this.tallyCategories(
        rows.map((row) => ({
          name: row.categoria,
          count: (row as { _count?: { _all?: number } })._count?._all ?? 1,
        })),
      );
    }
  }

  private tallyCategories(
    entries: Array<{ name?: string | null; count?: number | null }>,
  ) {
    const counts = new Map<string, number>();
    for (const entry of entries) {
      const name = (entry.name ?? "").trim();
      if (!name) continue;
      counts.set(name, (counts.get(name) ?? 0) + (entry.count ?? 1));
    }
    const items = [...counts.entries()]
      .map(([name, count]) => ({ name, count }))
      .sort((left, right) => left.name.localeCompare(right.name, "es"));
    return { items, total: items.length };
  }

  async findAll(user: TenantUser, query: ProductsQueryDto = {}): Promise<any> {
    const companyId = requireTenant(user);
    const pagination = normalizePagePagination({
      page: query.page,
      limit: query.limit,
    });
    const search = query.search?.trim();
    const category = query.category?.trim();
    const categories = (query.categories ?? "")
      .split(",")
      .map((value) => value.trim())
      .filter((value) => value.length > 0);
    const sourceContext =
      await this.productSourceResolver.resolveForCompany(companyId);
    if (
      sourceContext.source === "FULLPOS" ||
      sourceContext.source === "FULLPOS_DIRECT"
    ) {
      try {
        const response = await this.catalogProducts.findAll({
          companyId,
          source: sourceContext.source,
          fullposCompanyId: sourceContext.fullposCompanyId,
        });
        const filtered = this.filterCatalogProducts(response.items, {
          search,
          category,
          categories,
          includeArchived: query.includeArchived === "true" || query.archivedOnly === "true",
          archivedOnly: query.archivedOnly === "true",
        });
        return toPageResult(
          filtered.slice(pagination.skip, pagination.skip + pagination.take),
          pagination,
          filtered.length,
        );
      } catch (error) {
        if (!this.allowLocalFallback) {
          throw error;
        }

        const message = error instanceof Error ? error.message : String(error);
        this.logger.warn(
          `FULLPOS products failed; falling back to LOCAL because PRODUCTS_ALLOW_LOCAL_FALLBACK=true. error=${message}`,
        );
        // fall through to LOCAL
      }
    }

    const where: Prisma.ProductWhereInput = {
        companyId,
        ...(query.archivedOnly === "true" ? { archivedAt: { not: null } } : query.includeArchived === "true" ? {} : { archivedAt: null }),
        ...(category ? { categoria: category } : {}),
        ...(categories.length > 0 ? { categoria: { in: categories } } : {}),
        ...(search
          ? {
              OR: [
                { nombre: { contains: search, mode: "insensitive" } },
                { codigo: { contains: search, mode: "insensitive" } },
                { categoria: { contains: search, mode: "insensitive" } },
              ],
            }
          : {}),
        ...(query.warehouseId
          ? { warehouseStocks: { some: { warehouseId: query.warehouseId } } }
          : {}),
      };
    try {
      const [products, total] = await Promise.all([
        this.prisma.product.findMany({
          where,
          orderBy: [{ nombre: "asc" }, { id: "asc" }],
          skip: pagination.skip,
          take: pagination.take,
          select: this.catalogProductSelect(),
        }),
        pagination.explicit
          ? this.prisma.product.count({ where })
          : Promise.resolve(null),
      ]);
      return toPageResult(
        products.map((p) => this.mapProduct(p)),
        pagination,
        total,
      );
    } catch (error) {
      if (!this.isSchemaMismatch(error)) throw error;
      if (query.archivedOnly === "true") throw error;
      const legacyWhere: Prisma.ProductWhereInput = where;
      const [products, total] = await Promise.all([
        this.prisma.product.findMany({
          where: legacyWhere,
          orderBy: [{ nombre: "asc" }, { id: "asc" }],
          skip: pagination.skip,
          take: pagination.take,
          select: this.legacyCatalogProductSelect(),
        }),
        pagination.explicit
          ? this.prisma.product.count({ where: legacyWhere })
          : Promise.resolve(null),
      ]);
      return toPageResult(
        products.map((p) => this.mapProduct(p as Product)),
        pagination,
        total,
      );
    }
  }

  private filterCatalogProducts(
    items: any[],
    filters: {
      search?: string;
      category?: string;
      categories?: string[];
      includeArchived: boolean;
      archivedOnly?: boolean;
    },
  ) {
    const search = filters.search?.toLowerCase();
    const category = filters.category?.toLowerCase();
    const categorySet = new Set(
      (filters.categories ?? []).map((value) => value.toLowerCase()),
    );
    return items.filter((item) => {
      if (filters.archivedOnly && !(item.archived || item.archivedAt)) return false;
      if (!filters.includeArchived && (item.archived || item.archivedAt)) {
        return false;
      }
      const itemCategory =
        `${item.categoria ?? item.categoriaNombre ?? ""}`.toLowerCase();
      if (category && itemCategory !== category) {
        return false;
      }
      if (categorySet.size > 0 && !categorySet.has(itemCategory)) {
        return false;
      }
      if (!search) return true;
      return [item.nombre, item.codigo, item.categoria, item.categoriaNombre]
        .join(" ")
        .toLowerCase()
        .includes(search);
    });
  }

  async findOne(user: TenantUser, id: string): Promise<any> {
    const companyId = requireTenant(user);
    const sourceContext =
      await this.productSourceResolver.resolveForCompany(companyId);
    if (
      sourceContext.source === "FULLPOS" ||
      sourceContext.source === "FULLPOS_DIRECT"
    ) {
      try {
        return await this.catalogProducts.findOne(id, {
          companyId,
          source: sourceContext.source,
          fullposCompanyId: sourceContext.fullposCompanyId,
        });
      } catch (error) {
        if (!this.allowLocalFallback) {
          throw error;
        }

        const message = error instanceof Error ? error.message : String(error);
        this.logger.warn(
          `FULLPOS product lookup failed; falling back to LOCAL because PRODUCTS_ALLOW_LOCAL_FALLBACK=true. id=${id} error=${message}`,
        );
        // fall through to LOCAL
      }
    }

    let product: Product | null = null;
    try {
      product = await this.prisma.product.findFirst({
        where: { id, companyId },
      });
    } catch (error) {
      if (!this.isSchemaMismatch(error)) throw error;
      product = await this.prisma.product.findFirst({
        where: { id, companyId },
      });
    }
    if (!product) throw new NotFoundException("Product not found");
    return this.productResponse(this.prisma, companyId, product.id);
  }

  async update(
    user: TenantUser,
    id: string,
    dto: UpdateProductDto,
  ): Promise<any> {
    const companyId = requireTenant(user);
    await this.assertWritable(companyId);
    const hasLegacyStockEcho = dto.stock !== undefined && dto.stock !== null;
    await this.assertActiveProduct(companyId, id);
    return this.prisma.$transaction(async (tx) => {
      const normalizedCodeForLookup = this.hasProductCodeInput(dto)
        ? this.normalizeProductCodeForLookup(this.normalizeProductCode(dto))
        : null;
      if (normalizedCodeForLookup) {
        const existingByCode = await this.findByNormalizedCode(
          tx,
          companyId,
          normalizedCodeForLookup,
        );
        if (existingByCode && existingByCode.id !== id) {
          this.logProductSave({
            action: "update",
            decision: "reject-duplicate-code",
            companyId,
            productId: id,
            normalizedCode: normalizedCodeForLookup,
            operationId: dto.operationId,
            result: "conflict",
          });
          throw new ConflictException(
            "Ya existe un producto con ese código en esta empresa",
          );
        }
      }

      const imagePatch = this.normalizeUpdateImagePatch(dto, companyId);
      const fiscalData = await this.normalizeProductFiscalInput(
        tx,
        companyId,
        dto,
      );
      const current = await tx.product.findFirst({
        where: { id, companyId },
        select: {
          stock: true,
          itemType: true,
          trackInventory: true,
          unitOfMeasureId: true,
          unitOfMeasure: {
            select: {
              id: true,
              code: true,
              name: true,
              symbol: true,
              allowDecimals: true,
              precision: true,
            },
          },
        },
      });
      if (!current) {
        throw new NotFoundException("Producto no encontrado");
      }
      const inventoryEnabled = await this.companyInventoryEnabled(
        tx,
        companyId,
      );
      if (inventoryEnabled && hasLegacyStockEcho) {
        const echoedStock = new Prisma.Decimal(dto.stock ?? 0);
        validateQuantityForUnit({
          quantity: echoedStock,
          unit: this.mapUnitOfMeasure(current.unitOfMeasure),
          label: "stock del producto",
          allowZero: true,
        });
        if (!echoedStock.equals(new Prisma.Decimal(current.stock ?? 0))) {
          throw new BadRequestException(
            "El stock no se puede cambiar desde la edición del producto. Usa ajuste de stock.",
          );
        }
      }
      const requestedNextClassification = this.normalizeProductClassification(
        dto,
        current as Pick<Product, "itemType" | "trackInventory">,
      );
      const nextClassification = inventoryEnabled
        ? requestedNextClassification
        : {
            ...requestedNextClassification,
            trackInventory: false,
          };
      const currentClassification = this.normalizeProductClassification(
        {},
        current as Pick<Product, "itemType" | "trackInventory">,
      );
      const itemTypeChanges =
        nextClassification.itemType !== currentClassification.itemType;
      const trackInventoryChanges =
        nextClassification.trackInventory !==
        currentClassification.trackInventory;
      const onlyCompanyInventoryDisableForcesOff =
        !inventoryEnabled &&
        !itemTypeChanges &&
        currentClassification.trackInventory === true &&
        nextClassification.trackInventory === false;
      if (
        itemTypeChanges ||
        (trackInventoryChanges && !onlyCompanyInventoryDisableForcesOff)
      ) {
        await this.assertProductClassificationCanChange(tx, companyId, id);
      }
      const measurementUnitsEnabled = await this.measurementUnitsEnabled(
        tx,
        companyId,
      );
      const requestedUnitOfMeasureId = measurementUnitsEnabled
        ? dto.unitOfMeasureId
        : undefined;
      const unitOfMeasure =
        requestedUnitOfMeasureId === undefined
          ? this.mapUnitOfMeasure(current.unitOfMeasure)
          : await this.resolveUnitOfMeasure(
              tx,
              companyId,
              requestedUnitOfMeasureId,
            );
      if (
        requestedUnitOfMeasureId !== undefined &&
        unitOfMeasure.id !== current.unitOfMeasureId
      ) {
        const hasStock = new Prisma.Decimal(current.stock ?? 0).abs().gt(0);
        const referenceCount = Object.values(await this.protectedProductReferenceCounts(tx,companyId,id))
          .reduce((sum,count)=>sum+count,0);
        if (hasStock || referenceCount > 0) {
          throw new BadRequestException(
            "No se puede cambiar la unidad de medida de un producto con stock o historial.",
          );
        }
      }
      const data = {
        nombre: dto.nombre,
        codigo: this.hasProductCodeInput(dto)
          ? this.normalizeProductCode(dto)
          : undefined,
        categoria: dto.categoria,
        precio:
          dto.precio === undefined ? undefined : new Prisma.Decimal(dto.precio),
        costo:
          dto.costo === undefined ? undefined : new Prisma.Decimal(dto.costo),
        itemType:
          dto.itemType === undefined && dto.trackInventory === undefined
            ? undefined
            : nextClassification.itemType,
        trackInventory: !inventoryEnabled
          ? false
          : dto.itemType === undefined && dto.trackInventory === undefined
            ? undefined
            : nextClassification.trackInventory,
        unitOfMeasureId:
          requestedUnitOfMeasureId === undefined ? undefined : unitOfMeasure.id,
        ...fiscalData,
        ...imagePatch.data,
      };

      if (
        dto.fotoUrl !== undefined &&
        imagePatch.normalizedImagePath !== undefined &&
        dto.fotoUrl !== imagePatch.normalizedImagePath
      ) {
        this.logger.log(
          `normalize update image path: "${dto.fotoUrl}" -> "${imagePatch.normalizedImagePath ?? ""}"`,
        );
      }

      const hasPersistedChange = Object.values(data).some(
        (value) => value !== undefined,
      );
      if (!hasPersistedChange) {
        return this.productResponse(tx, companyId, id);
      }

      try {
        const updateResult = await tx.product.updateMany({
          where: { id, companyId, archivedAt: null },
          data,
        });
        if (updateResult.count !== 1) {
          throw new NotFoundException("Producto no encontrado");
        }
        const updated = await tx.product.findFirst({
          where: { id, companyId, archivedAt: null },
        });
        if (!updated) {
          throw new NotFoundException("Producto no encontrado");
        }
        const prune = await this.pruneSafeDuplicateProducts(
          tx,
          companyId,
          updated,
        );
        this.logProductSave({
          action: "update",
          decision: "update-by-id",
          companyId,
          productId: updated.id,
          normalizedCode: normalizedCodeForLookup,
          operationId: dto.operationId,
          result: `updated deletedDuplicates=${prune.deleted} skippedDuplicates=${prune.skipped}`,
        });
        await this.enqueueProductTelemetry(tx, {
          companyId,
          actorUserId: user.id,
          eventType: "PRODUCT_UPDATED",
          productId: updated.id,
        });
        return this.productResponse(tx, companyId, updated.id);
      } catch (error) {
        if (this.isUniqueConstraint(error)) {
          throw new ConflictException(
            "Ya existe un producto con ese código en esta empresa",
          );
        }
        if (!this.isSchemaMismatch(error)) throw error;
        const updateResult = await tx.product.updateMany({
          where: { id, companyId },
          data,
        });
        if (updateResult.count !== 1) {
          throw new NotFoundException("Producto no encontrado");
        }
        const updated = await tx.product.findFirst({
          where: { id, companyId },
        });
        if (!updated) {
          throw new NotFoundException("Producto no encontrado");
        }
        await this.pruneSafeDuplicateProducts(tx, companyId, updated);
        await this.enqueueProductTelemetry(tx, {
          companyId,
          actorUserId: user.id,
          eventType: "PRODUCT_UPDATED",
          productId: updated.id,
          metadata: { path: "schema_mismatch_fallback" },
        });
        return this.productResponse(tx, companyId, updated.id);
      }
    });
  }

  async adjustStock(
    user: TenantUser,
    id: string,
    dto: AdjustProductStockDto,
  ): Promise<any> {
    const companyId = requireTenant(user);
    const source = await this.assertWritable(companyId);
    if (!source.supportsStockAdjustment) {
      throw new ConflictException(
        "La fuente de productos actual no permite ajustes de stock.",
      );
    }

    return this.prisma.$transaction(async (tx) => {
      const current = await tx.product.findFirst({
        where: { id, companyId, archivedAt: null },
        select: {
          id: true,
          stock: true,
          itemType: true,
          trackInventory: true,
          unitOfMeasureId: true,
          unitOfMeasure: {
            select: {
              id: true,
              code: true,
              name: true,
              symbol: true,
              category: true,
              allowDecimals: true,
              precision: true,
              active: true,
            },
          },
        },
      });
      if (!current) {
        throw new NotFoundException("Producto no encontrado o archivado");
      }
      if (!(await this.companyInventoryEnabled(tx, companyId))) {
        throw new BadRequestException(
          "El control de inventario esta desactivado para esta empresa.",
        );
      }
      if (
        (current.itemType ?? ProductItemType.PRODUCT) !==
          ProductItemType.PRODUCT ||
        (current.trackInventory ?? true) !== true
      ) {
        throw new BadRequestException(
          "Este articulo no maneja inventario fisico.",
        );
      }

      const unitOfMeasure = this.mapUnitOfMeasure(current.unitOfMeasure);
      const hasCountedStock = dto.stock !== undefined && dto.stock !== null;
      const hasDelta = dto.delta !== undefined && dto.delta !== null;
      if (hasCountedStock === hasDelta) {
        throw new BadRequestException(
          "Indica stock contado o delta, pero no ambos.",
        );
      }
      const operationId = this.normalizeNullableText(dto.operationId);
      const operationPayloadHash = operationId ? createHash("sha256").update(JSON.stringify({
        productId: id,
        stock: hasCountedStock ? new Prisma.Decimal(dto.stock!).toString() : null,
        delta: hasDelta ? new Prisma.Decimal(dto.delta!).toString() : null,
        warehouseId: this.normalizeNullableText(dto.warehouseId),
        reason: this.normalizeNullableText(dto.reason),
        expectedCurrentStock: dto.expectedCurrentStock == null ? null : new Prisma.Decimal(dto.expectedCurrentStock).toString(),
      })).digest("hex") : null;
      if (operationId) {
        await this.lockOfflineOperation(tx, companyId, "inventory.adjust", operationId);
        const existingMovement = await tx.inventoryMovement.findFirst({
          where: { companyId, operationId },
          select: {
            productId: true,
            warehouseId: true,
            quantityDelta: true,
            type: true,
            reason: true,
            sourceType: true,
            operationPayloadHash: true,
          },
        });
        if (existingMovement) {
          const matches = existingMovement.operationPayloadHash
            ? existingMovement.operationPayloadHash === operationPayloadHash
            : hasDelta && existingMovement.productId === id &&
              this.decimalEquals(existingMovement.quantityDelta, dto.delta) &&
              (!dto.warehouseId || existingMovement.warehouseId === dto.warehouseId) &&
              existingMovement.reason === (dto.reason?.trim() || "Ajuste manual de stock") &&
              existingMovement.sourceType === "PRODUCT_STOCK_ADJUSTMENT";
          if (!matches) {
            throw new ConflictException({
              code: "INVENTORY_OPERATION_PAYLOAD_MISMATCH",
              message:
                "Esta operacion de inventario ya fue aplicada con datos distintos.",
              operationId,
            });
          }
          return this.productResponse(tx, companyId, id);
        }
      }
      const warehouse = await this.resolveInventoryWarehouse(
        tx,
        companyId,
        dto.warehouseId,
        { rejectAmbiguousGlobal: !dto.warehouseId },
      );
      if (hasCountedStock) {
        const countedStock = new Prisma.Decimal(dto.stock ?? 0);
        const expectedCurrentStock =
          dto.expectedCurrentStock === undefined ||
          dto.expectedCurrentStock === null
            ? new Prisma.Decimal(current.stock ?? 0)
            : new Prisma.Decimal(dto.expectedCurrentStock);
        validateQuantityForUnit({
          quantity: countedStock,
          unit: unitOfMeasure,
          label: "stock del producto",
          allowZero: true,
        });
        validateQuantityForUnit({
          quantity: expectedCurrentStock,
          unit: unitOfMeasure,
          label: "stock esperado del producto",
          allowZero: true,
        });
        if (!countedStock.equals(expectedCurrentStock)) {
          await this.inventoryMutationService().setCountedStockInTransaction(
            tx,
            {
              companyId,
              productId: id,
              warehouseId: warehouse.id,
              countedQuantity: countedStock,
              expectedCurrentQuantity: expectedCurrentStock,
              sourceType: "PRODUCT_STOCK_COUNT",
              sourceId: id,
              operationId,
              operationPayloadHash,
              reason: dto.reason?.trim() || "Conteo fisico de stock",
              createdByUserId: user.id,
            },
          );
        }
      } else {
        const delta = new Prisma.Decimal(dto.delta ?? 0);
        if (delta.equals(0)) {
          throw new BadRequestException("El delta de stock no puede ser cero.");
        }
        validateQuantityForUnit({
          quantity: delta.abs(),
          unit: unitOfMeasure,
          label: "delta de stock",
        });
        const input = {
          companyId,
          productId: id,
          warehouseId: warehouse.id,
          quantity: delta.abs(),
          type: delta.gt(0)
            ? InventoryMovementType.ADJUSTMENT_IN
            : InventoryMovementType.ADJUSTMENT_OUT,
          sourceType: "PRODUCT_STOCK_ADJUSTMENT",
          sourceId: id,
          operationId,
          operationPayloadHash,
          reason: dto.reason?.trim() || "Ajuste manual de stock",
          createdByUserId: user.id,
        };
        if (delta.gt(0)) {
          await this.inventoryMutationService().increaseStockInTransaction(
            tx,
            input,
          );
        } else {
          await this.inventoryMutationService().decreaseStockInTransaction(
            tx,
            input,
          );
        }
      }

      await this.telemetry?.enqueueBusinessEvent(tx, {
        companyId,
        actorUserId: user.id,
        eventType: "INVENTORY_ADJUSTED",
        entityType: "product",
        entityId: id,
        feature: "INVENTORY",
        metadata: {
          adjustment_mode: hasCountedStock ? "counted_stock" : "delta",
          warehouse_id: warehouse.id,
        },
      });

      return this.productResponse(tx, companyId, id);
    }, PRODUCT_INVENTORY_TRANSACTION_OPTIONS);
  }

  async remove(user: TenantUser, id: string) {
    const companyId = requireTenant(user);
    await this.assertWritable(companyId);
    const existing = await this.prisma.product.findFirst({
      where: { id, companyId },
      select: { id: true, archivedAt: true },
    });
    if (!existing) {
      const removed=await this.prisma.productLifecycleEvent.findFirst({where:{companyId,productId:id,action:'PRODUCT_DELETED'}});
      if(removed)return {ok:true};
      throw new NotFoundException('Producto no encontrado');
    }
    if (existing.archivedAt) throw new ConflictException({
      code: "PRODUCT_ARCHIVED", message: "El producto está archivado. No se eliminó.", canReactivate:true,
    });
    try { await this.prisma.$transaction(async (tx) => {
      await this.lockOfflineOperation(tx, companyId, "product.create", id);
      const [locked] = await tx.$queryRaw<Array<{ id: string; stock: Prisma.Decimal; archivedAt: Date | null }>>`
        SELECT id, stock, archived_at AS "archivedAt" FROM "Product"
        WHERE id = ${id}::uuid AND company_id = ${companyId}::uuid FOR UPDATE
      `;
      if (!locked) return;
      if (locked.archivedAt) throw new ConflictException({
        code: "PRODUCT_ARCHIVED", message: "El producto está archivado. No se eliminó.",
      });
      const stocks = await tx.warehouseStock.findMany({ where: { companyId, productId: id } });
      const total = stocks.reduce((sum, row) => sum.plus(row.quantity), new Prisma.Decimal(0));
      const actual = new Prisma.Decimal(locked.stock);
      if (!actual.equals(total) || actual.lt(0) || stocks.some(row => row.quantity.lt(0))) {
        throw new ConflictException({code:"PRODUCT_STOCK_INCONSISTENT",
          message:"Las existencias necesitan revisión. No se eliminó el producto.", canArchive:false});
      }
      if (!actual.equals(0) || stocks.some(row => !row.quantity.equals(0))) {
        throw new ConflictException({code:"PRODUCT_HAS_STOCK",
          message:"El producto conserva existencias. Puedes archivarlo sin perderlas.", canArchive:true});
      }
      const references = await this.protectedProductReferenceCounts(
        tx,
        companyId,
        id,
      );
      if (this.hasProtectedProductHistory(references)) {
        throw this.productHasHistoryConflict(references);
      }
      try {
        await tx.product.deleteMany({ where: { id, companyId } });
      } catch (error) {
        if (
          error instanceof Prisma.PrismaClientKnownRequestError &&
          error.code === "P2003"
        ) {
          throw this.productHasHistoryConflict();
        }
        throw error;
      }
      await this.enqueueProductTelemetry(tx, {
        companyId,
        actorUserId: user.id,
        eventType: "PRODUCT_DELETED",
        productId: id,
      });
      await this.recordLifecycle(tx,user,id,'PRODUCT_DELETED',{},`delete:${id}`);
    }); } catch(error) {
      if(error instanceof ConflictException){
        const response=error.getResponse();
        const code=typeof response==='object'?(response as {code?:string}).code:undefined;
        try { await this.prisma.$transaction(tx=>this.recordLifecycle(tx,user,id,'PRODUCT_DELETE_REJECTED',{code:code??'CONFLICT'})); }
        catch(auditError){this.logger.error('Could not record rejected product deletion',auditError instanceof Error?auditError.stack:undefined);}
      }
      throw error;
    }
    return { ok: true };
  }

  private async lockLifecycleProduct(tx: Prisma.TransactionClient, companyId: string, id: string) {
    await tx.$queryRaw`SELECT id FROM "Product" WHERE company_id=${companyId}::uuid AND id=${id}::uuid FOR UPDATE`;
    const product=await tx.product.findFirst({where:{companyId,id}});
    if(!product) throw new NotFoundException('Producto no encontrado');
    return product;
  }

  private async lifecycleSnapshot(tx: Prisma.TransactionClient, user: TenantUser, id: string) {
    const companyId=requireTenant(user);
    const product=await tx.product.findFirst({where:{companyId,id}});
    if(!product) throw new NotFoundException('Producto no encontrado');
    const references=await this.protectedProductReferenceCounts(tx,companyId,id);
    const stocks=await tx.warehouseStock.findMany({where:{companyId,productId:id},orderBy:{warehouseId:'asc'}});
    const total=stocks.reduce((sum,row)=>sum.plus(row.quantity),new Prisma.Decimal(0));
    const consistent=product.stock.equals(total)&&!product.stock.lt(0)&&stocks.every(row=>!row.quantity.lt(0));
    const movements=await tx.inventoryMovement.findMany({where:{companyId,productId:id},orderBy:[{createdAt:'asc'},{id:'asc'}],take:3});
    const initial=movements.length===1?movements[0]:null;
    const warehouse=initial?await tx.warehouse.findFirst({where:{companyId,id:initial.warehouseId,isActive:true}}):null;
    const company=await tx.company.findUnique({where:{id:companyId},select:{inventoryEnabled:true}});
    const noCommercialReferences=Object.entries(references).every(([key,count])=>key==='inventoryMovements'||count===0);
    const onlyInitial=!!initial&&initial.type==='INITIAL_STOCK'&&initial.sourceType==='PRODUCT_CREATE'&&
      initial.reason==='PRODUCT_INITIAL_STOCK'&&initial.previousQuantity.equals(0)&&initial.quantityDelta.gt(0)&&
      initial.resultingQuantity.equals(initial.quantityDelta)&&product.stock.equals(initial.resultingQuantity)&&
      references.inventoryMovements===1&&stocks.every(row=>row.warehouseId===initial.warehouseId
        ?row.quantity.equals(initial.resultingQuantity):row.quantity.equals(0))&&!!warehouse;
    const status=product.annulledAt?'ANNULLED':product.archivedAt?'ARCHIVED':'ACTIVE';
    const enabled=this.config.get<string>('PRODUCT_LIFECYCLE_ANNULMENT_ENABLED')==='true';
    const canAnnul=enabled&&user.role==='ADMIN'&&status!=='ANNULLED'&&consistent&&onlyInitial&&noCommercialReferences&&
      company?.inventoryEnabled!==false&&product.trackInventory&&product.itemType==='PRODUCT';
    const canDelete=status==='ACTIVE'&&consistent&&product.stock.equals(0)&&
      stocks.every(row=>row.quantity.equals(0))&&!this.hasProtectedProductHistory(references);
    return {productId:id,companyId,status,lifecycleVersion:product.lifecycleVersion,
      stock:product.stock.toNumber(),stockConsistent:consistent,
      warehouseStocks:stocks.map(row=>({warehouseId:row.warehouseId,quantity:row.quantity.toNumber()})),
      references,canDelete,
      canArchive:status==='ACTIVE',canRestore:status==='ARCHIVED',canAnnul,
      annulmentOperationId:product.annulmentOperationId,
      reason:!consistent?'Las existencias necesitan revisión.':status==='ANNULLED'?'El alta ya está anulada.':
        canAnnul?'Solo conserva la carga inicial. Puede anularse con confirmación.':
        status==='ARCHIVED'?'Conserva sus existencias e historial. Puedes restaurarlo.':
        canDelete?'Sin existencias ni historial. Puedes eliminarlo definitivamente.':
        'Conserva las existencias y el historial. Puedes archivar el producto.',
      initialMovementId:initial?.id??null,
      events:await tx.productLifecycleEvent.findMany({where:{companyId,productId:id},orderBy:[{createdAt:'desc'},{id:'desc'}],take:30})};
  }

  async lifecycle(user: TenantUser,id:string) {
    const companyId=requireTenant(user);
    await this.assertWritable(companyId);
    return this.prisma.$transaction(tx=>this.lifecycleSnapshot(tx,user,id),PRODUCT_INVENTORY_TRANSACTION_OPTIONS);
  }

  async annul(user: TenantUser,id:string,input:AnnulProductDto) {
    const companyId=requireTenant(user);
    if(user.role!=='ADMIN')throw new ForbiddenException('Solo el administrador puede anular el alta.');
    if(this.config.get<string>('PRODUCT_LIFECYCLE_ANNULMENT_ENABLED')!=='true')throw new NotFoundException('Anulación no habilitada.');
    if(!input?.operationId||!Number.isInteger(input.expectedVersion)||input.expectedVersion<0||
      typeof input.reason!=='string'||input.reason.trim().length<10||input.reason.length>500){
      throw new BadRequestException('Comprueba la confirmación y el motivo de la anulación.');
    }
    await this.assertWritable(companyId);
    try {
      return await this.prisma.$transaction(async tx=>{
        const product=await this.lockLifecycleProduct(tx,companyId,id);
        if(product.annulledAt){
          if(product.annulmentOperationId!==input.operationId||product.annulmentReason!==input.reason.trim()){
            throw new ConflictException({code:'PRODUCT_ANNULLED',message:'Este producto ya tiene el alta anulada. Actualiza su estado.'});
          }
          return {ok:true,annulled:true,replayed:true,product:await this.productResponse(tx,companyId,id)};
        }
        if(product.lifecycleVersion!==input.expectedVersion)throw new ConflictException({
          code:'PRODUCT_LIFECYCLE_CHANGED',message:'El producto cambió. Comprueba sus datos antes de anularlo.'});
        const snapshot=await this.lifecycleSnapshot(tx,user,id);
        if(!snapshot.canAnnul||!snapshot.initialMovementId)throw new ConflictException({
          code:'PRODUCT_ANNUL_NOT_ALLOWED',message:'No se puede anular esta alta con seguridad. Puedes conservarla archivada.',details:snapshot});
        const initial=await tx.inventoryMovement.findFirstOrThrow({where:{id:snapshot.initialMovementId,companyId,productId:id}});
        await this.inventoryMutationService().decreaseStockInTransaction(tx,{
          companyId,productId:id,warehouseId:initial.warehouseId,quantity:initial.quantityDelta,
          type:InventoryMovementType.ADJUSTMENT_OUT,sourceType:'PRODUCT_ANNULMENT',sourceId:id,
          sourceItemId:initial.id,operationId:`product-annul:${input.operationId}`,
          reason:input.reason.trim(),createdByUserId:user.id,
        });
        await tx.product.updateMany({where:{companyId,id,annulledAt:null},data:{
          archivedAt:product.archivedAt??new Date(),annulledAt:new Date(),annulledByUserId:user.id,
          annulmentReason:input.reason.trim(),annulmentOperationId:input.operationId,annulledInitialMovementId:initial.id,
        }});
        await this.enqueueProductTelemetry(tx,{companyId,actorUserId:user.id,eventType:'PRODUCT_ANNULLED',productId:id,
          metadata:{initial_movement_id:initial.id,operation_id:input.operationId}});
        await this.recordLifecycle(tx,user,id,'PRODUCT_ANNULLED',{initialMovementId:initial.id},`annul:${input.operationId}`);
        return {ok:true,annulled:true,replayed:false,product:await this.productResponse(tx,companyId,id)};
      },PRODUCT_INVENTORY_TRANSACTION_OPTIONS);
    }catch(error){
      if(this.isUniqueConstraint(error))throw new ConflictException({code:'PRODUCT_OPERATION_CONFLICT',
        message:'La operación ya pertenece a otro registro. Actualiza antes de continuar.'});
      throw error;
    }
  }

  private async assertActiveProduct(companyId: string, productId: string) {
    const product = await this.prisma.product.findFirst({
      where: { id: productId, companyId, archivedAt: null },
      select: { id: true },
    });
    if (!product) {
      throw new NotFoundException("Producto no encontrado o archivado");
    }
  }

  async archive(user: TenantUser, id: string) {
    const companyId = requireTenant(user);
    await this.assertWritable(companyId);
    const existing = await this.prisma.product.findFirst({
      where: { id, companyId },
      select: { id: true, archivedAt: true },
    });
    if (!existing) {
      throw new NotFoundException("Producto no encontrado");
    }
    if (existing.archivedAt) {
      return {
        ok: true,
        archived: true,
        product: await this.productResponse(this.prisma, companyId, id),
      };
    }
    await this.prisma.$transaction(async (tx) => {
      await tx.$queryRaw`SELECT id FROM "Product" WHERE company_id=${companyId}::uuid AND id=${id}::uuid FOR UPDATE`;
      const changed=await tx.product.updateMany({
        where: { id, companyId, archivedAt: null },
        data: { archivedAt: new Date() },
      });
      if(changed.count===1) {
        await this.recordLifecycle(tx,user,id,'PRODUCT_ARCHIVED');
        await this.enqueueProductTelemetry(tx, {
        companyId,
        actorUserId: user.id,
        eventType: "PRODUCT_ARCHIVED",
        productId: id,
      });
      }
    });
    return {
      ok: true,
      archived: true,
      product: await this.productResponse(this.prisma, companyId, id),
    };
  }

  async reactivate(user: TenantUser, id: string) {
    const companyId = requireTenant(user);
    await this.assertWritable(companyId);
    return this.prisma.$transaction(async (tx) => {
      await tx.$queryRaw`SELECT id FROM "Product" WHERE company_id=${companyId}::uuid AND id=${id}::uuid FOR UPDATE`;
      const existing = await tx.product.findFirst({
        where: { id, companyId },
        select: { id: true, archivedAt: true, annulledAt:true, codigo:true },
      });
      if (!existing) {
        throw new NotFoundException("Producto no encontrado");
      }
      if(existing.annulledAt) throw new ConflictException({code:'PRODUCT_ANNULLED',
        message:'El alta está anulada y conserva su historial. No puede restaurarse.'});
      if(existing.codigo){
        const collision=await tx.product.findFirst({where:{companyId,id:{not:id},codigo:{equals:existing.codigo,mode:'insensitive'}},select:{id:true}});
        if(collision)throw new ConflictException({code:'PRODUCT_CODE_CONFLICT',message:'Otro producto utiliza este código. No se restauró.'});
      }
      if (!existing.archivedAt) {
        return {
          ok: true,
          archived: false,
          product: await this.productResponse(tx, companyId, id),
        };
      }

      await this.licenses.assertCanCreateProductInTransaction(tx, companyId);
      await tx.product.updateMany({
        where: { id, companyId, archivedAt: { not: null } },
        data: { archivedAt: null },
      });
      await this.enqueueProductTelemetry(tx, {
        companyId,
        actorUserId: user.id,
        eventType: "PRODUCT_REACTIVATED",
        productId: id,
      });
      await this.recordLifecycle(tx,user,id,'PRODUCT_REACTIVATED');
      return {
        ok: true,
        archived: false,
        product: await this.productResponse(tx, companyId, id),
      };
    }, PRODUCT_INVENTORY_TRANSACTION_OPTIONS);
  }

  async purgeAllForDebug(user: TenantUser) {
    requireTenant(user);
    throw new NotFoundException("La purga no está disponible en la aplicación.");
  }

  /**
   * Explicit SELECT for the catalog listing (/products).
   *
   * Keeps every column the response contract needs (all consumed by the
   * Flutter POS + PWA clients) and only skips columns the mobile/desktop/web
   * clients never read (raw storage metadata). The output shape produced by
   * mapProduct() is unchanged for consumed fields; the skipped ones were
   * already emitted as null for products without images.
   */
  private catalogProductSelect(): Prisma.ProductSelect {
    return {
      id: true,
      companyId: true,
      nombre: true,
      codigo: true,
      categoria: true,
      costo: true,
      precio: true,
      stock: true,
      itemType: true,
      trackInventory: true,
      taxTreatment: true,
      taxRate: true,
      taxPriceMode: true,
      imagen: true,
      imageKey: true,
      imageUpdatedAt: true,
      archivedAt: true,
      annulledAt: true,
      annulmentOperationId: true,
      annulmentReason: true,
      annulledByUserId: true,
      lifecycleVersion: true,
      unitOfMeasureId: true,
      unitOfMeasure: {
        select: {
          id: true,
          code: true,
          name: true,
          symbol: true,
          category: true,
          allowDecimals: true,
          precision: true,
          active: true,
        },
      },
    };
  }

  private legacyCatalogProductSelect(): Prisma.ProductSelect {
    return {
      id: true,
      companyId: true,
      archivedAt: true,
      nombre: true,
      codigo: true,
      categoria: true,
      costo: true,
      precio: true,
      stock: true,
      taxTreatment: true,
      taxRate: true,
      taxPriceMode: true,
      imagen: true,
      imageKey: true,
      imageUpdatedAt: true,
    };
  }

  private mapProduct(product: Product) {
    const productAny = product as any;
    const imageKey =
      typeof productAny.imageKey === "string" ? productAny.imageKey : null;
    const fotoUrl = imageKey
      ? this.buildProductMediaUrl(product.id)
      : this.resolveUrl(product.imagen ?? null);
    return {
      ...product,
      lifecycleStatus: productAny.annulledAt ? 'ANNULLED' : product.archivedAt ? 'ARCHIVED' : 'ACTIVE',
      fotoUrl,
      imageKey,
      storageProvider: imageKey
        ? "r2"
        : (productAny.imageStorageProvider ?? null),
      imageMimeType: productAny.imageMimeType ?? null,
      imageOriginalFileName: productAny.imageOriginalFileName ?? null,
      imageUpdatedAt: productAny.imageUpdatedAt ?? null,
      codigo: productAny.codigo ?? null,
      code: productAny.codigo ?? null,
      sku: productAny.codigo ?? null,
      barcode: productAny.codigo ?? null,
      stock: Number(product.stock ?? 0),
      cantidadDisponible: Number(product.stock ?? 0),
      stockDecimal: product.stock?.toString?.() ?? String(product.stock ?? 0),
      itemType: productAny.itemType ?? "PRODUCT",
      trackInventory: productAny.trackInventory !== false,
      categoria: product.categoria ?? null,
      categoriaNombre: product.categoria ?? null,
      unitOfMeasureId: productAny.unitOfMeasureId ?? DEFAULT_UNIT_OF_MEASURE_ID,
      unitOfMeasure: this.mapUnitOfMeasure(productAny.unitOfMeasure),
      taxTreatment: productAny.taxTreatment ?? "INHERIT",
      taxRate: productAny.taxRate == null ? null : Number(productAny.taxRate),
      taxPriceMode: productAny.taxPriceMode ?? null,
      archivedAt: productAny.archivedAt ?? null,
      archived: productAny.archivedAt != null,
      estado: productAny.archivedAt == null ? "activo" : "archivado",
      activo: productAny.archivedAt == null,
    };
  }

  private resolveUrl(url: string | null): string | null {
    if (!url) return null;

    const extractUploadsPath = (value: string): string | null => {
      const normalized = value.replace(/\\/g, "/").trim();
      const marker = "/uploads/";
      const markerIndex = normalized.indexOf(marker);
      if (markerIndex >= 0) {
        return normalized.substring(markerIndex);
      }
      if (normalized.startsWith("uploads/")) {
        return `/${normalized}`;
      }
      if (normalized.startsWith("./uploads/")) {
        return normalized.substring(1);
      }
      return null;
    };

    if (/^https?:\/\//i.test(url)) {
      if (!this.publicBaseUrl) return url;

      try {
        const parsed = new URL(url);
        const publicHost = new URL(this.publicBaseUrl).host.toLowerCase();
        const currentHost = parsed.host.toLowerCase();
        const normalizedPath = extractUploadsPath(parsed.pathname);

        // Preserve fully-qualified URLs to external hosts.
        // Do not rewrite FULLPOS-hosted upload URLs to the API public host unless
        // they are already served from the same domain.
        if (currentHost !== publicHost) {
          return url;
        }

        if (normalizedPath) {
          const query = parsed.search ?? "";
          return `${this.publicBaseUrl}${normalizedPath}${query}`;
        }
      } catch {
        return url;
      }

      return url;
    }

    const uploadsPath = extractUploadsPath(url);
    if (uploadsPath) {
      if (!this.publicBaseUrl) return uploadsPath;
      return `${this.publicBaseUrl}${uploadsPath}`;
    }

    if (!this.publicBaseUrl) return url;
    const normalized = url.startsWith("/") ? url : `/${url}`;
    return `${this.publicBaseUrl}${normalized}`;
  }

  private normalizeUpdateImagePatch(
    dto: UpdateProductDto,
    companyId: string,
  ): {
    normalizedImagePath: string | null | undefined;
    data: {
      imagen?: string | null;
      imageStorageProvider?: string | null;
      imageKey?: string | null;
      imageMimeType?: string | null;
      imageOriginalFileName?: string | null;
      imageUpdatedAt?: Date | null;
    };
  } {
    const hasFotoUrl = Object.prototype.hasOwnProperty.call(dto, "fotoUrl");
    const hasImageKey = Object.prototype.hasOwnProperty.call(dto, "imageKey");
    if (!hasFotoUrl && !hasImageKey) {
      return { normalizedImagePath: undefined, data: {} };
    }

    if (dto.fotoUrl === null || dto.imageKey === null) {
      return {
        normalizedImagePath: null,
        data: {
          imagen: null,
          imageStorageProvider: null,
          imageKey: null,
          imageMimeType: null,
          imageOriginalFileName: null,
          imageUpdatedAt: null,
        },
      };
    }

    const rawIdentity = dto.imageKey ?? dto.fotoUrl;
    if (this.isProductPresentationUrl(rawIdentity)) {
      return { normalizedImagePath: undefined, data: {} };
    }

    const imageKey = this.extractR2Key(rawIdentity);
    if (imageKey) {
      this.assertImageKeyBelongsToTenant(imageKey, companyId);
      return {
        normalizedImagePath: this.buildObjectMediaUrl(imageKey),
        data: {
          imagen: this.buildObjectMediaUrl(imageKey),
          imageStorageProvider: "r2",
          imageKey,
          imageMimeType: dto.imageMimeType?.trim() || null,
          imageOriginalFileName: dto.imageOriginalFileName?.trim() || null,
          imageUpdatedAt: new Date(),
        },
      };
    }

    const normalizedImagePath = hasFotoUrl
      ? this.normalizeImagePathForStorage(dto.fotoUrl)
      : undefined;
    if (normalizedImagePath === undefined) {
      return { normalizedImagePath: undefined, data: {} };
    }
    if (normalizedImagePath === null) {
      return { normalizedImagePath: undefined, data: {} };
    }

    return {
      normalizedImagePath,
      data: {
        imagen: normalizedImagePath,
        imageStorageProvider: null,
        imageKey: null,
        imageMimeType: null,
        imageOriginalFileName: null,
        imageUpdatedAt: null,
      },
    };
  }

  private isProductPresentationUrl(raw?: string | null): boolean {
    const value = (raw ?? "").trim();
    if (!value) return true;

    try {
      const parsed = new URL(value, "https://daleventa.local");
      return (
        parsed.pathname === "/media/products" ||
        parsed.pathname.startsWith("/media/products/") ||
        parsed.pathname === "/api/media/products" ||
        parsed.pathname.startsWith("/api/media/products/")
      );
    } catch {
      return false;
    }
  }

  private assertImageKeyBelongsToTenant(
    imageKey: string | null,
    companyId: string,
  ) {
    if (!imageKey) return;
    const expectedPrefix = `uploads/companies/${companyId}/`;
    if (!imageKey.startsWith(expectedPrefix)) {
      throw new BadRequestException("La imagen no pertenece a esta empresa");
    }
  }

  private normalizeImagePathForStorage(raw?: string | null): string | null {
    if (raw === undefined || raw === null) return null;

    const extractUploadsPath = (value: string): string | null => {
      const normalized = value.replace(/\\/g, "/").trim();
      const marker = "/uploads/";
      const markerIndex = normalized.indexOf(marker);
      if (markerIndex >= 0) {
        return normalized.substring(markerIndex);
      }
      if (normalized.startsWith("uploads/")) {
        return `/${normalized}`;
      }
      if (normalized.startsWith("./uploads/")) {
        return normalized.substring(1);
      }
      return null;
    };

    const value = raw.trim();
    if (!value) return null;

    if (/^https?:\/\//i.test(value)) {
      try {
        const parsed = new URL(value);
        const uploadsPath = extractUploadsPath(parsed.pathname);
        if (uploadsPath) {
          if (!this.publicBaseUrl) return value;
          try {
            const publicHost = new URL(this.publicBaseUrl).host.toLowerCase();
            const currentHost = parsed.host.toLowerCase();
            if (currentHost === publicHost) return uploadsPath;
          } catch {
            return value;
          }
          return value;
        }
        return value;
      } catch {
        return null;
      }
    }

    const uploadsPath = extractUploadsPath(value);
    if (uploadsPath) return uploadsPath;

    return null;
  }

  private extractR2Key(raw?: string | null): string | null {
    const value = (raw ?? "").trim().replace(/\\/g, "/");
    if (!value || value.includes("..")) return null;

    const normalizeKey = (candidate: string): string | null => {
      const key = candidate.trim().replace(/^\/+/, "");
      if (!key || key.includes("..") || key.includes("\\")) return null;
      return key.startsWith("uploads/companies/") ? key : null;
    };

    const direct = normalizeKey(value);
    if (direct) return direct;

    try {
      const parsed = new URL(value, "https://daleventa.local");
      const queryKey = parsed.searchParams.get("key");
      const fromQuery = normalizeKey(queryKey ?? "");
      if (fromQuery) return fromQuery;

      const marker = "/uploads/companies/";
      const markerIndex = parsed.pathname.indexOf(marker);
      if (markerIndex >= 0) {
        return normalizeKey(parsed.pathname.substring(markerIndex + 1));
      }
    } catch {
      // Keep falling through to path-style checks.
    }

    const marker = "/uploads/companies/";
    const markerIndex = value.indexOf(marker);
    if (markerIndex >= 0) {
      return normalizeKey(value.substring(markerIndex + 1));
    }

    return null;
  }

  private buildObjectMediaUrl(imageKey: string) {
    const path = `/media/object?key=${encodeURIComponent(imageKey)}`;
    return this.publicBaseUrl ? `${this.publicBaseUrl}${path}` : path;
  }

  private buildProductMediaUrl(productId: string) {
    const path = `/media/products/${encodeURIComponent(productId)}`;
    return this.publicBaseUrl ? `${this.publicBaseUrl}${path}` : path;
  }

  private normalizePublicBaseUrl(raw: string) {
    const value = raw.trim().replace(/\/$/, "");
    if (!value) return "";
    if (value.includes(" ") || value.includes('"') || value.includes("'")) {
      this.logger.warn(
        "PUBLIC_BASE_URL/API_BASE_URL inválido para construir URLs públicas de media",
      );
      return "";
    }
    if (/localhost|31\.97\.99\.70/i.test(value)) {
      this.logger.warn(
        "PUBLIC_BASE_URL/API_BASE_URL apunta a localhost/IP antigua; se usarán rutas relativas de media",
      );
      return "";
    }
    if (
      process.env.NODE_ENV === "production" &&
      !value.startsWith("https://")
    ) {
      this.logger.warn(
        "PUBLIC_BASE_URL/API_BASE_URL debe usar https:// en producción para media",
      );
      return "";
    }
    return value;
  }
}
