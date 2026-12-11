import { posTicketCheckoutIdentity } from "./pos-ticket-checkout";

describe("POS shared-ticket checkout identity", () => {
  it("requires an update before an old POS key can create a new sale", () => {
    expect(() => posTicketCheckoutIdentity({ clientRequestId: "pos_old-request" }))
      .toThrow("Actualiza FullPOS");
  });
  it("requires the identity for an official client even with a legacy request prefix", () => {
    expect(() => posTicketCheckoutIdentity({ clientRequestId: "sale_req_old" },
      { platform: "Windows", appVersion: "1.0.8" })).toThrow("Actualiza FullPOS");
  });
  it("retains the unrelated non-POS API contract", () => {
    expect(posTicketCheckoutIdentity({ clientRequestId: "external-order" })).toBeNull();
  });
  it("requires a durable request key and bounds the company-scoped ticket key", () => {
    expect(() => posTicketCheckoutIdentity({ posTicketId: "ticket" })).toThrow();
    expect(() => posTicketCheckoutIdentity({ clientRequestId: "pos_request", posTicketId: "x".repeat(129) })).toThrow();
    expect(posTicketCheckoutIdentity({ clientRequestId: "pos_request", posTicketId: " ticket " })).toBe("ticket");
  });
});
