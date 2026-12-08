import { EcfDocumentQueryService } from "./ecf-document-query.service";
import { Role } from "@prisma/client";

describe("POS e-CF readiness", () => {
  const originalEmission = process.env.DOSA_EMISSION_ENABLED;
  beforeAll(() => { process.env.DOSA_EMISSION_ENABLED = "true"; });
  afterAll(() => { if (originalEmission === undefined) delete process.env.DOSA_EMISSION_ENABLED; else process.env.DOSA_EMISSION_ENABLED = originalEmission; });
  const user = { id: "operator", role: Role.ADMIN, companyId: "company-a" };

  function setup(certificationStatus = "AUTHORIZED_SANDBOX", enabled = true) {
    const prisma = {
      company: { findUnique: jest.fn().mockResolvedValue({ planCode: null }) },
      licenseCompanyOverride: { findUnique: jest.fn().mockResolvedValue(null) },
      ecfCompanyConfiguration: {
        findUnique: jest.fn().mockResolvedValue({
          enabled, provider: "DOSA", certificationStatus, environment: "SANDBOX", allowedTypes: ["E31", "E32", "E34"],
        }),
      },
      ecfSequence: {
        findMany: jest.fn().mockResolvedValue([]),
      },
      ecfDgiiAuthorizedSequence: { findMany: jest.fn().mockResolvedValue(
        ["E31", "E32"].map(documentType => ({ documentType, authorizationNumber: "SYNTHETIC",
          rangeFrom: 1, rangeTo: 100, approvedQuantity: 100, expiresAt: new Date("2035-12-31T23:59:59.999Z") }))),
      },
      appConfig: { findFirst: jest.fn().mockResolvedValue({ rnc: "101000001" }) },
      ecfDosaCompanyCredential: { findFirst: jest.fn().mockResolvedValue({ present: { apiKeyTest: true } }) },
    };
    return { prisma, service: new EcfDocumentQueryService(prisma as any) };
  }

  it("does not offer a selector for a newly activated company", async () => {
    const { service } = setup("NOT_STARTED");
    expect(await service.capabilities(user)).toMatchObject({ enabled: true, posReady: false });
  });

  it("requires remaining numbering even after certification", async () => {
    const { service, prisma } = setup();
    prisma.ecfSequence.findMany.mockResolvedValue([
      { documentType: "E31", nextNumber: 11, endNumber: 10 },
    ] as never);
    expect(await service.capabilities(user)).toMatchObject({ posReady: false, posAvailableTypes: [] });
  });

  it("offers only available sale types, scoped to the current company", async () => {
    const { service, prisma } = setup();
    prisma.ecfSequence.findMany.mockResolvedValue([
      { documentType: "E32", nextNumber: 10, endNumber: 10 },
    ] as never);
    expect(await service.capabilities(user)).toMatchObject({ posReady: true, posAvailableTypes: ["E32"] });
    expect(prisma.ecfSequence.findMany).toHaveBeenCalledWith(expect.objectContaining({
      where: {
        companyId: "company-a", environment: "SANDBOX", active: true, documentType: { in: ["E31", "E32"] },
        OR: [{ validUntil: null }, { validUntil: { gt: expect.any(Date) } }],
      },
    }));
  });

  it("does not offer the selector before certification, even with numbering", async () => {
    const { service, prisma } = setup("NOT_STARTED");
    prisma.ecfSequence.findMany.mockResolvedValue([
      { documentType: "E32", nextNumber: 1, endNumber: 10 },
    ] as never);
    expect((await service.capabilities(user)).posReady).toBe(false);
  });

  it("does not query numbering for a disabled company", async () => {
    const { service, prisma } = setup("AUTHORIZED_SANDBOX", false);
    expect((await service.capabilities(user)).posReady).toBe(false);
    expect(prisma.ecfSequence.findMany).not.toHaveBeenCalled();
    expect(prisma.ecfDgiiAuthorizedSequence.findMany).not.toHaveBeenCalled();
  });

  it("requires this environment's valid authorization as well as its range", async () => {
    const { prisma, service } = setup();
    prisma.ecfSequence.findMany.mockResolvedValue([{ documentType: "E31", nextNumber: 1, endNumber: 10 }] as never);
    prisma.ecfDgiiAuthorizedSequence.findMany.mockResolvedValue([]);
    expect(await service.capabilities(user)).toMatchObject({ posReady: false, posAvailableTypes: [], e31SequenceDueDate: null });
    expect(prisma.ecfDgiiAuthorizedSequence.findMany).toHaveBeenCalledWith({
      where: { companyId: user.companyId, environment: "SANDBOX", documentType: { in: ["E31", "E32"] } },
    });
  });

  it("projects the declared E31 date and rejects missing, expired or out-of-range authorizations", async () => {
    const { prisma, service } = setup();
    prisma.ecfSequence.findMany.mockResolvedValue([{ documentType: "E31", nextNumber: 5, endNumber: 10 }] as never);
    expect(await service.capabilities(user)).toMatchObject({ posReady: true, e31SequenceDueDate: "2035-12-31" });
    for (const override of [{ expiresAt: null }, { expiresAt: new Date("2000-01-01") }, { rangeTo: 4 }]) {
      prisma.ecfDgiiAuthorizedSequence.findMany.mockResolvedValue([{ documentType: "E31", authorizationNumber: "SYNTHETIC",
        rangeFrom: 1, rangeTo: 10, approvedQuantity: 10, expiresAt: new Date("2035-12-31"), ...override }]);
      expect(await service.capabilities(user)).toMatchObject({ posReady: false, e31SequenceDueDate: null });
    }
  });
});
