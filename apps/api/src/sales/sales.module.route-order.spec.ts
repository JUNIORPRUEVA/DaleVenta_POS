import { SalesModule } from "./sales.module";
import { OpenSalesTicketsController } from "./open-sales-tickets.controller";
import { SalesController } from "./sales.controller";

describe("SalesModule route order", () => {
  it("registers /sales/open-tickets before the :id route", () => {
    const controllers = Reflect.getMetadata(
      "controllers",
      SalesModule,
    ) as unknown[];
    expect(Array.isArray(controllers)).toBe(true);
    const openTicketsIndex = controllers.indexOf(OpenSalesTicketsController);
    const salesIndex = controllers.indexOf(SalesController);
    expect(openTicketsIndex).toBeGreaterThanOrEqual(0);
    expect(salesIndex).toBeGreaterThanOrEqual(0);
    // Express resuelve por orden de registro: la ruta literal debe ir antes de
    // `@Get(":id")` o `/sales/open-tickets` se interpreta como una venta.
    expect(openTicketsIndex).toBeLessThan(salesIndex);
  });
});
