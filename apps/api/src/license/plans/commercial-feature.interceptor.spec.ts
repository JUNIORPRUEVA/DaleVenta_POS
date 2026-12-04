import { lastValueFrom, of } from 'rxjs';
import { CommercialFeatureInterceptor, requiredCommercialFeature } from './commercial-feature.interceptor';

describe('commercial authorization at HTTP entry', () => {
  it.each(['/ecf/config', '/ECF/config', '/api/ecf/config', '/ecf/dosa/certification-intent', '/ecf/documents/prepare', '/ecf/documents/prepare-consumo'])('guards %s', path => {
    expect(requiredCommercialFeature('POST', path, { enabled: true })).toBe('ecf');
  });
  it('keeps disabling, history, recovery and ordinary sales available', () => {
    expect(requiredCommercialFeature('PATCH', '/ecf/config', { enabled: false })).toBeNull();
    expect(requiredCommercialFeature('GET', '/ecf/documents')).toBeNull();
    expect(requiredCommercialFeature('POST', '/ecf/documents/one/recover-dosa')).toBeNull();
    expect(requiredCommercialFeature('POST', '/sales', {})).toBeNull();
    expect(requiredCommercialFeature('PATCH', '/ecf/config', null as any)).toBe('ecf');
  });
  it('uses authenticated company only and does not execute the handler on denial', async () => {
    const check = jest.fn().mockRejectedValue(new Error('PLAN_FEATURE_NOT_INCLUDED'));
    const interceptor = new CommercialFeatureInterceptor({ assertFeatureAllowed: check } as any);
    const next = { handle: jest.fn(() => of('executed')) };
    const context = { switchToHttp: () => ({ getRequest: () => ({ method: 'PATCH', path: '/ecf/config',
      user: { companyId: 'company-a' }, body: { enabled: true, companyId: 'company-b' } }) }) };
    await expect(lastValueFrom(interceptor.intercept(context as any, next))).rejects.toThrow('PLAN_FEATURE_NOT_INCLUDED');
    expect(check).toHaveBeenCalledWith('company-a', 'ecf');
    expect(next.handle).not.toHaveBeenCalled();
  });
});
