import { updaterNetworkAlertKey } from './guardian.updater-alert-policy';

const incident = {
  companyId: 'company-a', deviceId: 'device-a', module: 'updater', severity: 'SEV3',
  occurredAt: new Date('2026-12-10T12:01:00Z'),
  payload: { message: "Failed host lookup (OS Error 11001)" },
};

describe('updater network alerts', () => {
  it('groups a repeated DNS occurrence in a stable six hour bucket', () => {
    const first = updaterNetworkAlertKey(incident);
    expect(first).toBeTruthy();
    expect(updaterNetworkAlertKey({ ...incident, occurredAt: new Date('2026-12-10T17:59:00Z') })).toBe(first);
    expect(updaterNetworkAlertKey({ ...incident, occurredAt: new Date('2026-12-10T18:01:00Z') })).not.toBe(first);
  });
  it('isolates company, device, cause and severity without embedding their values', () => {
    const key = updaterNetworkAlertKey(incident);
    expect(key).not.toContain(incident.companyId);
    for (const change of [{ companyId: 'company-b' }, { deviceId: 'device-b' },
      { severity: 'SEV4' }, { payload: { message: 'connection timeout' } }]) {
      expect(updaterNetworkAlertKey({ ...incident, ...change })).not.toBe(key);
    }
  });
  it.each([
    { module: 'cash' }, { module: 'fiscal' }, { severity: 'SEV1' }, { severity: 'SEV2' },
    { payload: { message: 'permission denied timeout' } },
    { payload: { message: 'TLS certificate timeout' } },
    { payload: { message: 'signature hash mismatch' } },
    { payload: { message: 'unknown exception' } },
  ])('never groups critical or non-network incidents: %j', change => {
    expect(updaterNetworkAlertKey({ ...incident, ...change })).toBeNull();
  });
});
