import { ConfigService } from '@nestjs/config';
import { Prisma } from '@prisma/client';
import { UsageTelemetryService } from './usage-telemetry.service';

describe('UsageTelemetryService reliable outbox', () => {
  const companyId = '11111111-1111-4111-8111-111111111111';

  function buildService(overrides: { config?: Record<string, string>; prisma?: any } = {}) {
    const prisma = overrides.prisma ?? {
      telemetryOutbox: {
        create: jest.fn(),
        updateMany: jest.fn(),
        count: jest.fn(),
        findFirst: jest.fn(),
      },
      $queryRaw: jest.fn(),
    };
    const config = {
      get: jest.fn((key: string) => {
        const values: Record<string, string> = {
          APPYRA_USAGE_TELEMETRY_ENABLED: 'true',
          APPYRA_USAGE_API_BASE_URL: 'https://appyra.test',
          APPYRA_USAGE_INGEST_SECRET: 'secret',
          ...overrides.config,
        };
        return values[key];
      }),
    } as unknown as ConfigService;
    return { service: new UsageTelemetryService(prisma as never, config), prisma, config };
  }

  beforeEach(() => {
    jest.useFakeTimers().setSystemTime(new Date('2026-09-07T05:00:00.000Z'));
    jest.restoreAllMocks();
  });

  afterEach(() => {
    jest.useRealTimers();
  });

  it('persists canonical schema-v1 events without sensitive metadata', async () => {
    const { service, prisma } = buildService();
    prisma.telemetryOutbox.create.mockImplementation(async (args: any) => ({
      id: 'outbox-1',
      ...args.data,
    }));

    const row = await service.enqueueEvent({
      companyId,
      eventType: 'PRODUCT_CREATED',
      actorUserId: 'user-1',
      entityType: 'product',
      entityId: 'product-1',
      feature: 'PRODUCTS',
      metadata: {
        sku: 'P-1',
        password: 'never',
        items: [{ productId: 'private' }],
      },
    });

    expect(row).toBeTruthy();
    expect(prisma.telemetryOutbox.create).toHaveBeenCalledTimes(1);
    const data = prisma.telemetryOutbox.create.mock.calls[0][0].data;
    expect(data.schemaVersion).toBe(1);
    expect(data.companyId).toBe(companyId);
    expect(data.eventType).toBe('PRODUCT_CREATED');
    expect(data.payload).toEqual(
      expect.objectContaining({
        eventId: data.eventId,
        event_id: data.eventId,
        schemaVersion: 1,
        schema_version: 1,
        companyId,
        business_id: companyId,
        eventType: 'PRODUCT_CREATED',
        event_type: 'PRODUCT_CREATED',
        actorUserId: 'user-1',
        actor_user_id: 'user-1',
        entityType: 'product',
        entityId: 'product-1',
        feature: 'PRODUCTS',
        deviceId: `daleventas-api-${companyId}`,
        platform: 'api',
      }),
    );
    expect(data.payload.metadata).toMatchObject({
      sku: 'P-1',
      privacy: 'minimal_activity_metadata',
    });
    expect(data.payload.metadata.password).toBeUndefined();
    expect(data.payload.metadata.items).toBeUndefined();
  });

  it('coalesces duplicate dedupe keys locally', async () => {
    const { service, prisma } = buildService();
    prisma.telemetryOutbox.create.mockRejectedValue(
      new Prisma.PrismaClientKnownRequestError('Unique constraint failed', {
        code: 'P2002',
        clientVersion: 'test',
      }),
    );

    await expect(
      service.enqueueEvent({
        companyId,
        eventType: 'MODULE_USED',
        feature: 'SALES',
        dedupeKey: `${companyId}:device:sales`,
      }),
    ).resolves.toBeNull();
  });

  /**
   * Regresión del defecto detectado en UAT con PostgreSQL real: bajo
   * concurrencia (4 aperturas de turno simultáneas) el `telemetry_outbox.create`
   * dentro de la transacción SERIALIZABLE fallaba con P2034.
   *
   * Capturarlo NO basta: en PostgreSQL una sentencia fallida deja la
   * transacción abortada y el COMMIT se comporta como ROLLBACK (se observó la
   * API respondiendo 201 sin fila del turno = pérdida silenciosa). Por eso el
   * evento debe escribirse SIEMPRE fuera de la transacción del dominio.
   */
  it('escribe el evento fuera de la transacción del negocio aunque reciba un tx', async () => {
    const { service, prisma } = buildService();
    prisma.telemetryOutbox.create.mockResolvedValue({ id: 'outbox-1' });
    const tx = { telemetryOutbox: { create: jest.fn() } } as any;

    await service.enqueueBusinessEvent(tx, {
      companyId,
      actorUserId: 'user-1',
      eventType: 'CASH_SESSION_OPENED',
      entityType: 'cash_session',
      entityId: 'session-1',
      feature: 'CASH',
    });

    expect(prisma.telemetryOutbox.create).toHaveBeenCalledTimes(1);
    expect(tx.telemetryOutbox.create).not.toHaveBeenCalled();
  });

  it('nunca falla la operación de negocio cuando el outbox conflicta', async () => {
    const { service, prisma } = buildService();
    prisma.telemetryOutbox.create.mockRejectedValue(
      new Prisma.PrismaClientKnownRequestError('write conflict', {
        code: 'P2034',
        clientVersion: 'test',
      }),
    );
    const tx = { telemetryOutbox: { create: jest.fn() } } as any;

    await expect(
      service.enqueueBusinessEvent(tx, {
        companyId,
        actorUserId: 'user-1',
        eventType: 'CASH_SESSION_OPENED',
        entityType: 'cash_session',
        entityId: 'session-1',
        feature: 'CASH',
      }),
    ).resolves.toBeNull();
    expect(prisma.telemetryOutbox.create).toHaveBeenCalledTimes(1);
  });

  it('promotes client device headers into the Appyra payload', async () => {
    const { service, prisma } = buildService();
    prisma.telemetryOutbox.create.mockImplementation(async (args: any) => ({
      id: 'outbox-client-1',
      ...args.data,
    }));
    service.recordRequestUsage({
      user: { id: 'user-1', companyId },
      headers: {
        'x-client-platform': 'pwa',
        'x-client-device-family': 'web',
        'x-client-device-id': 'install-123',
        'x-client-device-model': 'Chrome',
        'x-client-app-version': '1.0.5+124',
        'x-client-os-version': 'Windows 11',
      },
      path: '/sales',
      method: 'GET',
    } as any);
    await Promise.resolve();

    expect(prisma.telemetryOutbox.create).toHaveBeenCalledTimes(1);
    const payload = prisma.telemetryOutbox.create.mock.calls[0][0].data.payload;
    expect(payload).toEqual(
      expect.objectContaining({
        business_id: companyId,
        app_code: 'DALEVENTAS_POS',
        event_type: 'MODULE_USED',
        feature_code: 'SALES',
        device_id: 'client-install-123',
        device_name: 'Chrome',
        device_type: 'web',
        platform: 'pwa',
        app_version: '1.0.5+124',
      }),
    );
    expect(payload.metadata).toEqual(
      expect.objectContaining({
        device_family: 'web',
        device_name: 'Chrome',
        app_version: '1.0.5+124',
        os_version: 'Windows 11',
      }),
    );
  });

  it('records a new installed version without waiting for the old version throttle', async () => {
    const { service, prisma } = buildService();
    const request = { user: { companyId }, path: '/sales', method: 'GET', headers: {
      'x-client-device-id': 'same-installation', 'x-client-platform': 'windows', 'x-client-app-version': '1.0.8+152',
    } };
    service.recordRequestUsage(request as any);
    service.recordRequestUsage(request as any);
    service.recordRequestUsage({ ...request, headers: { ...request.headers, 'x-client-app-version': '1.0.9+154' } } as any);
    await Promise.resolve();
    const calls = prisma.telemetryOutbox.create.mock.calls;
    expect(calls).toHaveLength(2);
    expect(calls.map((c: any) => c[0].data.payload.app_version)).toEqual(['1.0.8+152', '1.0.9+154']);
    expect(calls[0][0].data.dedupeKey).not.toBe(calls[1][0].data.dedupeKey);
    expect(calls[1][0].data.payload.metadata.client_version_reported).toBe(true);
  });

  it('claims pending events and delivers them through the Appyra batch endpoint', async () => {
    const fetchMock = jest.spyOn(global, 'fetch' as never).mockResolvedValue({
      ok: true,
      status: 200,
      text: jest.fn(),
    } as never);
    const { service, prisma } = buildService();
    prisma.$queryRaw.mockResolvedValue([
      {
        id: 'outbox-1',
        payload_json: {
          eventId: 'event-1',
          schemaVersion: 1,
          companyId,
          eventType: 'PRODUCT_CREATED',
        },
      },
    ]);
    prisma.telemetryOutbox.updateMany.mockResolvedValue({ count: 1 });

    const result = await service.processOutboxBatch();

    expect(result).toEqual({ ok: true, enabled: true, claimed: 1, sent: 1 });
    expect(fetchMock).toHaveBeenCalledWith(
      'https://appyra.test/api/usage/batch',
      expect.objectContaining({
        method: 'POST',
        headers: expect.objectContaining({
          'Content-Type': 'application/json',
          'x-usage-ingest-secret': 'secret',
        }),
        body: JSON.stringify({
          events: [
            {
              eventId: 'event-1',
              schemaVersion: 1,
              companyId,
              eventType: 'PRODUCT_CREATED',
            },
          ],
        }),
      }),
    );
    expect(prisma.telemetryOutbox.updateMany).toHaveBeenCalledWith(
      expect.objectContaining({
        data: expect.objectContaining({
          status: 'SENT',
          lockedAt: null,
          lockedBy: null,
          lastError: null,
        }),
      }),
    );
  });

  it('retries retryable delivery failures with backoff', async () => {
    jest.spyOn(global, 'fetch' as never).mockResolvedValue({
      ok: false,
      status: 503,
      text: jest.fn(async () => 'temporarily unavailable'),
    } as never);
    const { service, prisma } = buildService();
    prisma.$queryRaw.mockResolvedValue([
      {
        id: 'outbox-1',
        attempt_count: 1,
        payload_json: { eventId: 'event-1', schemaVersion: 1 },
      },
    ]);
    prisma.telemetryOutbox.updateMany.mockResolvedValue({ count: 1 });

    const result = await service.processOutboxBatch();

    expect(result).toEqual({
      ok: false,
      enabled: true,
      claimed: 1,
      sent: 0,
      status: 'PENDING',
      retryable: true,
    });
    expect(prisma.telemetryOutbox.updateMany).toHaveBeenCalledWith(
      expect.objectContaining({
        data: expect.objectContaining({
          status: 'PENDING',
          attemptCount: 2,
          lockedAt: null,
          lockedBy: null,
        }),
      }),
    );
  });

  it('dead-letters non-retryable delivery failures', async () => {
    jest.spyOn(global, 'fetch' as never).mockResolvedValue({
      ok: false,
      status: 400,
      text: jest.fn(async () => 'bad event'),
    } as never);
    const { service, prisma } = buildService();
    prisma.$queryRaw.mockResolvedValue([
      {
        id: 'outbox-1',
        attempt_count: 0,
        payload_json: { eventId: 'event-1', schemaVersion: 1 },
      },
    ]);
    prisma.telemetryOutbox.updateMany.mockResolvedValue({ count: 1 });

    const result = await service.processOutboxBatch();

    expect(result).toEqual({
      ok: false,
      enabled: true,
      claimed: 1,
      sent: 0,
      status: 'FAILED',
      retryable: false,
    });
    expect(prisma.telemetryOutbox.updateMany).toHaveBeenCalledWith(
      expect.objectContaining({
        data: expect.objectContaining({
          status: 'FAILED',
          attemptCount: 1,
          lockedAt: null,
          lockedBy: null,
        }),
      }),
    );
  });
});
