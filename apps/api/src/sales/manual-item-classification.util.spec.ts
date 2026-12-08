import { Prisma } from "@prisma/client";
import { resolveQuotationLineClassifications } from "./manual-item-classification.util";

const quotationLine = (
  name: string,
  qty: number | string | Prisma.Decimal = 1,
  price: number | string | Prisma.Decimal = 100,
  productId: string | null = null,
) => ({ productId, productNameSnapshot: name, qty, unitPrice: price });

const saleLine = (
  name: string,
  manualItemType?: string | null,
  qty: number | string = 1,
  price: number | string = 100,
  productId: string | null = null,
) => ({
  productId,
  productName: name,
  qty,
  priceSoldUnit: price,
  manualItemType,
});

describe("resolveQuotationLineClassifications", () => {
  it("matches by content even when the sale order differs", () => {
    expect(
      resolveQuotationLineClassifications(
        [saleLine("Servicio", "SERVICE", 2, 50), saleLine("Bien", "PRODUCT", 1, 100)],
        [quotationLine("Bien", 1, 100), quotationLine("Servicio", 2, 50)],
      ),
    ).toEqual(["PRODUCT", "SERVICE"]);
  });

  it("never reuses one declaration for two identical lines", () => {
    expect(
      resolveQuotationLineClassifications(
        [saleLine("Mismo", "SERVICE"), saleLine("Mismo", "PRODUCT")],
        [quotationLine("Mismo"), quotationLine("Mismo")],
      ),
    ).toEqual(["SERVICE", "PRODUCT"]);
  });

  it("refuses to guess when the content does not match", () => {
    expect(
      resolveQuotationLineClassifications(
        [saleLine("Otro", "PRODUCT", 1, 100)],
        [quotationLine("Bien", 1, 100)],
      ),
    ).toEqual([null]);
  });

  it("ignores declarations that target catalog products", () => {
    expect(
      resolveQuotationLineClassifications(
        [saleLine("Producto", "SERVICE", 1, 100, "uuid-1")],
        [quotationLine("Producto", 1, 100, "uuid-1")],
      ),
    ).toEqual([null]);
  });

  it("compares decimal amounts regardless of formatting", () => {
    expect(
      resolveQuotationLineClassifications(
        [saleLine("Bien", "PRODUCT", "1.00", "100.0")],
        [
          quotationLine(
            "Bien",
            new Prisma.Decimal("1"),
            new Prisma.Decimal("100.00"),
          ),
        ],
      ),
    ).toEqual(["PRODUCT"]);
  });

  it("returns null for lines the seller did not classify", () => {
    expect(
      resolveQuotationLineClassifications(
        [saleLine("Bien")],
        [quotationLine("Bien")],
      ),
    ).toEqual([null]);
  });

  it("rejects unknown classification values instead of trusting them", () => {
    expect(
      resolveQuotationLineClassifications(
        [saleLine("Bien", "OTHER")],
        [quotationLine("Bien")],
      ),
    ).toEqual([null]);
  });
});
