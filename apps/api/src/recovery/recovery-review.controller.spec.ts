import { INestApplication, ValidationPipe } from '@nestjs/common';
import { Test } from '@nestjs/testing';
import { AuthGuard } from '@nestjs/passport';
import request from 'supertest';
import { RolesGuard } from '../auth/roles.guard';
import { RecoveryReviewController } from './recovery-review.controller';
import { RecoveryReviewService } from './recovery-review.service';

// Routing, validation and CORS only. Authentication and service state are fixtures;
// tenant isolation/transactions are covered separately against real PostgreSQL.
describe('Recovery closure client capability HTTP contract',()=>{
  let app:INestApplication;
  const user={id:'user',companyId:'company',role:'CAJERO'};
  const service={submit:jest.fn(async()=>({status:'OPEN'})),reconcileRegistration:jest.fn(async()=>({status:'OPEN'}))};
  const body={sourceActionId:'attempt',actionType:'sales.create',operationId:'request',expectedAmount:7,payloadSummary:{}};
  beforeAll(async()=>{
    const module=await Test.createTestingModule({controllers:[RecoveryReviewController],
      providers:[{provide:RecoveryReviewService,useValue:service}]})
      .overrideGuard(AuthGuard('jwt')).useValue({canActivate:(context:any)=>{context.switchToHttp().getRequest().user=user;return true;}})
      .overrideGuard(RolesGuard).useValue({canActivate:()=>true}).compile();
    app=module.createNestApplication();
    app.useGlobalPipes(new ValidationPipe({whitelist:true,forbidNonWhitelisted:true,transform:true}));
    app.enableCors({origin:true,credentials:true,methods:['GET','HEAD','PUT','PATCH','POST','DELETE','OPTIONS']});
    await app.init();
  });
  afterAll(async()=>{await app?.close();});
  beforeEach(()=>jest.clearAllMocks());
  test.each([undefined,'0','01','1,1'])('legacy/unsupported capability %s cannot opt in',async(header)=>{
    const post=request(app.getHttpServer()).post('/recovery/reviews').send(body);
    if(header!==undefined)post.set('X-Recovery-Closure-Version',header);
    await post.expect(201);expect(service.submit).toHaveBeenCalledWith(user,body,false);
  });
  test('only the exact supported version opts the authenticated source in',async()=>{
    await request(app.getHttpServer()).post('/recovery/reviews').set('X-Recovery-Closure-Version','1').send(body).expect(201);
    expect(service.submit).toHaveBeenCalledWith(user,body,true);
  });
  test('web preflight permits the new capability header',async()=>{
    const result=await request(app.getHttpServer()).options('/recovery/reviews').set('Origin','http://localhost:4500')
      .set('Access-Control-Request-Method','POST').set('Access-Control-Request-Headers','content-type,x-recovery-closure-version').expect(204);
    expect(result.headers['access-control-allow-headers']).toContain('x-recovery-closure-version');
    expect(service.submit).not.toHaveBeenCalled();
  });
  test('journal-handoff proof is routed with the authenticated actor and explicit protocol version',async()=>{
    await request(app.getHttpServer()).post('/recovery/reviews/registration/request/reconcile')
      .set('X-Recovery-Closure-Version','1').send(body).expect(201);
    expect(service.reconcileRegistration).toHaveBeenCalledWith(user,'request',body,true);
  });
});
