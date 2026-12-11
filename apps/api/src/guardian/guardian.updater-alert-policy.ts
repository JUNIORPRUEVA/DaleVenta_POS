import { createHash } from 'node:crypto';

/** Limit repeated low-severity network alerts, preserving every incident.
 * Security, integrity, permissions and all non-updater incidents are excluded.
 * The occurrence bucket is durable across worker restarts and queue recovery.
 */
export function updaterNetworkAlertKey(incident: {
  companyId: string; deviceId?: string | null; module: string;
  severity: string; occurredAt: Date; payload: unknown;
}): string | null {
  if (incident.module !== 'updater' ||
      !['SEV3', 'SEV4'].includes(incident.severity)) return null;
  const payload = incident.payload as { message?: unknown } | null;
  const message = typeof payload?.message === 'string' ? payload.message : '';
  if (/certificate|TLS|HandshakeException|signature|hash|permission|denied/i.test(message)) return null;
  const cause = /11001|failed host lookup|ENOTFOUND|EAI_AGAIN|getaddrinfo/i.test(message)
    ? 'dns' : /timeout|timed out/i.test(message) ? 'timeout' : null;
  if (!cause) return null;
  const bucket = Math.floor(incident.occurredAt.getTime() / (6 * 60 * 60 * 1000));
  const key = createHash('sha256').update(JSON.stringify([
    incident.companyId, incident.deviceId || 'legacy-device', cause,
    incident.severity, bucket,
  ])).digest('hex');
  return `guardian:updater-network:${key}`;
}
