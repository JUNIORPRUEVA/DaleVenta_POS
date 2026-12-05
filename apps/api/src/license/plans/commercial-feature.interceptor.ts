import { CallHandler, ExecutionContext, Injectable, NestInterceptor } from '@nestjs/common';
import { defer, mergeMap, Observable } from 'rxjs';
import { LicenseEntitlementsService, LicenseFeature } from './license-entitlements.service';

/** HTTP entry barrier, complementary to transaction-level checks. Historical
 * reads, ordinary sales and recovery of an uncertain fiscal result stay usable. */
export function requiredCommercialFeature(method: string, path: string, body: Record<string, unknown> = {}): LicenseFeature | null {
  path = path.toLowerCase().split('?')[0].replace(/^\/api(?=\/)/, '').replace(/\/+$/, '');
  body = body && typeof body === 'object' ? body : {};
  if (['GET', 'HEAD', 'OPTIONS'].includes(method.toUpperCase())) return null;
  if (path === '/ecf/config' && body.enabled === false) return null;
  if (/^\/ecf\/documents\/[^/]+\/recover-dosa$/.test(path)) return null;
  if (path === '/ecf/sales-without-document') return null;
  if (path.startsWith('/ecf/')) return 'ecf';
  if (path === '/taxes' || path.startsWith('/taxes/')) return 'taxes';
  if (path === '/price-lists' || path.startsWith('/price-lists/')) return 'wholesale';
  return null;
}

@Injectable()
export class CommercialFeatureInterceptor implements NestInterceptor {
  constructor(private readonly entitlements: LicenseEntitlementsService) {}
  intercept(context: ExecutionContext, next: CallHandler): Observable<unknown> {
    const request = context.switchToHttp().getRequest();
    // Service/webhook authentication has its own company identity and guards.
    // Never take a company from an arbitrary body or URL for this decision.
    const companyId = request.user?.companyId;
    const feature = requiredCommercialFeature(request.method ?? 'GET', request.path ?? request.url ?? '', request.body);
    if (!companyId || !feature) return next.handle();
    return defer(() => this.entitlements.assertFeatureAllowed(companyId, feature)).pipe(mergeMap(() => next.handle()));
  }
}
