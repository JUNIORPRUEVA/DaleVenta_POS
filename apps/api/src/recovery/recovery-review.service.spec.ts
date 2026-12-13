import { BadRequestException, ConflictException, ForbiddenException, NotFoundException } from '@nestjs/common';
import { Prisma } from '@prisma/client';
import { RecoveryReviewService } from './recovery-review.service';

describe('Recovery review: conserved evidence and strict financial confirmation', () => {
  const companyId='11111111-1111-4111-8111-111111111111';
  const userId='22222222-2222-4222-8222-222222222222';
  const id='33333333-3333-4333-8333-333333333333';
  const sessionId='44444444-4444-4444-8444-444444444444';
  const user={id:userId,companyId,role:'ADMIN'} as any;
  let db:any;
  let row:any;
  let service:RecoveryReviewService;
  const autoCloseBefore=process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED;
  afterEach(()=>{if(autoCloseBefore===undefined)delete process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED;
    else process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED=autoCloseBefore;});
  beforeEach(()=>{
    delete process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED;
    row={id,companyId,sourceUserId:userId,sourceActionId:'cash.movement:one',actionType:'cash.movement',
      operationId:'one',originalSessionId:sessionId,expectedAmount:new Prisma.Decimal(7),
      payloadSummary:{operationId:'one',sessionId,type:'IN',amount:7},status:'OPEN',version:1,
      createdAt:new Date(),updatedAt:new Date()};
    db={
      recoveryReviewCase:{findFirst:jest.fn(async()=>row),findMany:jest.fn(async()=>[row]),
        updateMany:jest.fn(async({data}:any)=>{row={...row,...data,version:row.version+1};return {count:1};}),
        create:jest.fn(async({data}:any)=>({...data,id,version:1,status:'OPEN'}))},
      recoveryReviewEvent:{create:jest.fn(async()=>({})),findMany:jest.fn(async()=>[]),findFirst:jest.fn(async()=>null)},
      cashMovement:{findFirst:jest.fn(async()=>null)},cashSession:{findFirst:jest.fn(async()=>null)},
      sale:{findFirst:jest.fn(async()=>null)},$queryRaw:jest.fn(async()=>[]),
    };
    db.$transaction=jest.fn(async(work:any)=>work(db));
    service=new RecoveryReviewService(db);
  });
  test('non-admin cannot read or verify recovery cases, even their own',async()=>{
    const cashier={...user,role:'CAJERO'};
    await expect(service.list(cashier)).rejects.toBeInstanceOf(ForbiddenException);
    await expect(service.detail(cashier,id)).rejects.toBeInstanceOf(ForbiddenException);
    await expect(service.verify(cashier,id)).rejects.toBeInstanceOf(ForbiddenException);
    expect(db.recoveryReviewCase.findMany).not.toHaveBeenCalled();
    expect(db.cashMovement.findFirst).not.toHaveBeenCalled();
  });
  test('an unavailable record is never confirmed',async()=>{
    expect(await service.verify(user,id)).toMatchObject({status:'OPEN',verification:'NOT_FOUND',financiallyConfirmed:false});
    expect(db.recoveryReviewCase.updateMany).not.toHaveBeenCalled();
  });
  test.each([
    {amount:new Prisma.Decimal(8)}, {userId:'someone-else'},
    {sessionId:'another-shift'}, {type:'OUT'},
  ])('mismatched amount, actor, shift or movement type is retained: %p',async(change)=>{
    db.cashMovement.findFirst.mockResolvedValue({id:'movement-1',userId,sessionId,type:'IN',amount:new Prisma.Decimal(7),...change});
    expect(await service.verify(user,id)).toMatchObject({status:'OPEN',verification:'MISMATCH',needsIntervention:true});
    expect(db.recoveryReviewCase.updateMany).not.toHaveBeenCalled();
  });
  test('a missing expected amount prevents confirmation',async()=>{
    row.expectedAmount=null;
    db.cashMovement.findFirst.mockResolvedValue({id:'movement-1',userId,sessionId,type:'IN',amount:new Prisma.Decimal(7)});
    expect(await service.verify(user,id)).toMatchObject({verification:'MISMATCH',financiallyConfirmed:false});
  });
  test('exact registered operation is confirmed with an append-only event',async()=>{
    db.cashMovement.findFirst.mockResolvedValue({id:'movement-1',userId,sessionId,type:'IN',amount:new Prisma.Decimal(7)});
    expect(await service.verify(user,id)).toMatchObject({status:'RESOLVED_REGISTERED',registeredEntityId:'movement-1',financiallyConfirmed:true});
    expect(db.recoveryReviewEvent.create).toHaveBeenCalledWith(expect.objectContaining({data:expect.objectContaining({companyId,kind:'REGISTERED_VERIFIED',caseVersion:2})}));
    expect(db.cashMovement.findFirst).toHaveBeenCalledWith(expect.objectContaining({where:{companyId,operationId:'one'}}));
  });
  test('non-admin cannot make an administrative decision',async()=>{
    await expect(service.decide({...user,role:'CAJERO'},id,{decision:'NOT_PERFORMED',note:'Audited synthetic evidence',expectedVersion:1})).rejects.toBeInstanceOf(ForbiddenException);
  });
  test('closing confirmation checks the closing actor rather than opening actor',async()=>{
    row.actionType='cash.close';
    db.cashSession.findFirst.mockResolvedValue({id:sessionId,openedByUserId:'another-opener',closedByUserId:userId,
      status:'CLOSED',initialAmount:new Prisma.Decimal(0),closingAmount:new Prisma.Decimal(7)});
    expect(await service.verify(user,id)).toMatchObject({status:'RESOLVED_REGISTERED',financiallyConfirmed:true});
  });
  test('a close performed by another actor stays under review',async()=>{
    row.actionType='cash.close';
    db.cashSession.findFirst.mockResolvedValue({id:sessionId,openedByUserId:userId,closedByUserId:'another-closer',
      status:'CLOSED',initialAmount:new Prisma.Decimal(0),closingAmount:new Prisma.Decimal(7)});
    expect(await service.verify(user,id)).toMatchObject({status:'OPEN',verification:'MISMATCH'});
  });
  test('an open session is not evidence that its rejected close was performed',async()=>{
    row.actionType='cash.close';
    db.cashSession.findFirst.mockResolvedValue({id:sessionId,openedByUserId:userId,closedByUserId:null,
      status:'OPEN',closedAt:null,initialAmount:new Prisma.Decimal(0),closingAmount:null});
    expect(await service.verify(user,id)).toMatchObject({status:'OPEN',verification:'NOT_FOUND',financiallyConfirmed:false});
    expect(await service.decide(user,id,{decision:'NOT_PERFORMED',note:'Synthetic evidence: close not performed',expectedVersion:1}))
      .toMatchObject({status:'RESOLVED_NOT_PERFORMED',financiallyConfirmed:false});
  });
  test('a close committed during the review forbids declaring not performed',async()=>{
    row.actionType='cash.close';
    db.cashSession.findFirst.mockResolvedValueOnce({id:sessionId,status:'OPEN',closedAt:null})
      .mockResolvedValueOnce({id:sessionId,status:'CLOSED',closedAt:new Date()});
    await expect(service.decide(user,id,{decision:'NOT_PERFORMED',note:'Synthetic review with concurrent close',expectedVersion:1}))
      .rejects.toBeInstanceOf(ConflictException);
    expect(db.recoveryReviewCase.updateMany).not.toHaveBeenCalled();
  });
  test('an existing mismatched record forbids declaring not performed',async()=>{
    db.cashMovement.findFirst.mockResolvedValue({id:'related',userId,sessionId,type:'OUT',amount:new Prisma.Decimal(70)});
    await expect(service.decide(user,id,{decision:'NOT_PERFORMED',note:'Audited synthetic evidence',expectedVersion:1})).rejects.toBeInstanceOf(ConflictException);
  });
  test('human not-performed retains case and does not confirm a financial record',async()=>{
    expect(await service.decide(user,id,{decision:'NOT_PERFORMED',note:'Audited synthetic evidence',expectedVersion:1}))
      .toMatchObject({status:'RESOLVED_NOT_PERFORMED',financiallyConfirmed:false,retryFinancialOperation:false});
    expect(db.cashMovement.findFirst).toHaveBeenCalledTimes(2);
  });
  test('stale administrator decisions are rejected',async()=>{
    await expect(service.decide(user,id,{decision:'ESCALATE',note:'Audited synthetic evidence',expectedVersion:2})).rejects.toBeInstanceOf(ConflictException);
  });
  test('foreign or missing cases remain inaccessible',async()=>{
    db.recoveryReviewCase.findFirst.mockResolvedValue(null);
    await expect(service.detail(user,id)).rejects.toBeInstanceOf(NotFoundException);
    expect(db.recoveryReviewCase.findFirst).toHaveBeenCalledWith({where:{companyId,id}});
  });
  test('submission rejects identity substitution before persistence',async()=>{
    await expect(service.submit(user,{sourceActionId:'one',actionType:'cash.movement',operationId:'one',payloadSummary:{operationId:'two'}}))
      .rejects.toBeInstanceOf(BadRequestException);
    expect(db.recoveryReviewCase.create).not.toHaveBeenCalled();
  });
  test('submission rejects replacing the original expected amount',async()=>{
    await expect(service.submit(user,{sourceActionId:'one',actionType:'cash.movement',operationId:'one',expectedAmount:9,payloadSummary:{operationId:'one',amount:7}}))
      .rejects.toBeInstanceOf(BadRequestException);
  });
  test('a cashier resubmission automatically confirms an exact existing sale, without replaying it',async()=>{
    db.recoveryReviewCase.findFirst.mockImplementation(async()=>row);
    row=null;
    db.recoveryReviewCase.create.mockImplementation(async({data}:any)=>(row={...data,id,version:1,status:'OPEN',expectedAmount:new Prisma.Decimal(data.expectedAmount)}));
    db.sale.findFirst.mockResolvedValue({id:'sale-existing',userId,totalSold:new Prisma.Decimal(2033),cashSessionId:sessionId});
    const input={sourceActionId:'attempt-one',actionType:'sales.create' as const,operationId:'sale-request-one',
      expectedAmount:2033,originalSessionId:sessionId,payloadSummary:{clientRequestId:'sale-request-one',expectedTotalSold:2033,originCashSessionId:sessionId}};
    const cashier={...user,role:'CAJERO'};
    expect(await service.submit(cashier,input)).toMatchObject({status:'RESOLVED_REGISTERED',registeredEntityId:'sale-existing',financiallyConfirmed:true});
    expect(await service.submit(cashier,input)).toMatchObject({status:'RESOLVED_REGISTERED'});
    expect(db.recoveryReviewCase.create).toHaveBeenCalledTimes(1);
    expect(db.recoveryReviewEvent.create).toHaveBeenCalledTimes(2);
    expect(db.recoveryReviewEvent.create).toHaveBeenLastCalledWith(expect.objectContaining({data:expect.objectContaining({kind:'AUTO_REGISTERED_VERIFIED',actorRole:'CAJERO'})}));
    expect(db.sale.findFirst).toHaveBeenCalledWith(expect.objectContaining({where:{companyId,clientRequestId:'sale-request-one'}}));
    expect(Object.keys(db.sale)).toEqual(['findFirst']);
    await expect(service.list(cashier)).rejects.toBeInstanceOf(ForbiddenException);
  });
  test('ninety existing sales produce ninety individual audited confirmations',async()=>{
    db.recoveryReviewCase.findFirst.mockImplementation(async()=>row);
    db.recoveryReviewCase.create.mockImplementation(async({data}:any)=>(row={...data,id,version:1,status:'OPEN',expectedAmount:new Prisma.Decimal(data.expectedAmount)}));
    for(let index=0;index<90;index++) {
      row=null;
      db.sale.findFirst.mockResolvedValue({id:`sale-${index}`,userId,totalSold:new Prisma.Decimal(2033),cashSessionId:sessionId});
      expect(await service.submit({...user,role:'CAJERO'},{sourceActionId:`attempt-${index}`,actionType:'sales.create',operationId:`request-${index}`,
        expectedAmount:2033,originalSessionId:sessionId,payloadSummary:{clientRequestId:`request-${index}`,expectedTotalSold:2033,originCashSessionId:sessionId}}))
        .toMatchObject({status:'RESOLVED_REGISTERED',registeredEntityId:`sale-${index}`});
    }
    expect(db.recoveryReviewCase.updateMany).toHaveBeenCalledTimes(90);
    expect(db.recoveryReviewEvent.create).toHaveBeenCalledTimes(180);
  });
  test('a registered record changed between read and transaction is preserved for review',async()=>{
    db.cashMovement.findFirst.mockResolvedValueOnce({id:'one',userId,sessionId,type:'IN',amount:new Prisma.Decimal(7)})
      .mockResolvedValueOnce(null);
    await expect(service.verify(user,id)).rejects.toBeInstanceOf(ConflictException);
    expect(db.recoveryReviewCase.updateMany).not.toHaveBeenCalled();
  });
  test('automatic sweep resolves an orphan server case without a source journal',async()=>{
    row.actionType='sales.create';
    db.sale.findFirst.mockResolvedValue({id:'registered-sale',userId,totalSold:new Prisma.Decimal(7),cashSessionId:sessionId});
    expect(await service.reconcile({...user,role:'CAJERO'})).toMatchObject({items:[{status:'RESOLVED_REGISTERED',registeredEntityId:'registered-sale'}],nextCursor:null});
    expect(db.recoveryReviewCase.findMany).toHaveBeenCalledWith({where:{companyId,sourceUserId:userId,status:{notIn:['RESOLVED_REGISTERED','RESOLVED_NOT_PERFORMED','RESOLVED_UNREGISTERED']}},orderBy:{id:'asc'},take:25});
    expect(db.recoveryReviewEvent.create).toHaveBeenCalledWith(expect.objectContaining({data:expect.objectContaining({kind:'AUTO_REGISTERED_VERIFIED'})}));
  });
  test('administrator sweep covers company cases with the original source actor',async()=>{
    row.sourceUserId='another-cashier';row.actionType='sales.create';
    db.sale.findFirst.mockResolvedValue({id:'registered-sale',userId:row.sourceUserId,totalSold:new Prisma.Decimal(7),cashSessionId:sessionId});
    expect((await service.reconcile(user)).items[0]).toMatchObject({status:'RESOLVED_REGISTERED'});
    expect(db.recoveryReviewCase.findMany.mock.calls[0][0].where).not.toHaveProperty('sourceUserId');
  });
  test('even a three-day-old absent sale is not evidence of no payment',async()=>{
    row.actionType='sales.create';row.createdAt=new Date(Date.now()-3*86400000);
    expect((await service.reconcile(user)).items[0]).toMatchObject({status:'OPEN',financiallyConfirmed:false});
    expect(db.recoveryReviewCase.updateMany).not.toHaveBeenCalled();
  });
  test('orphan cash movement prevents a false not-performed decision',async()=>{
    row.actionType='sales.create';db.cashMovement.findFirst.mockResolvedValue({id:'orphan-movement'});
    expect(await service.verify(user,id)).toMatchObject({verification:'MISMATCH',status:'OPEN'});
    await expect(service.decide(user,id,{decision:'NOT_PERFORMED',expectedVersion:1,note:'Review attempt'})).rejects.toBeInstanceOf(ConflictException);
    expect(db.recoveryReviewCase.updateMany).not.toHaveBeenCalled();
  });
  test('foreign sweep cursor is rejected before reading cases',async()=>{
    db.recoveryReviewCase.findFirst.mockResolvedValue(null);
    await expect(service.reconcile({...user,role:'CAJERO'},id)).rejects.toBeInstanceOf(NotFoundException);
    expect(db.recoveryReviewCase.findFirst).toHaveBeenCalledWith({where:{companyId,sourceUserId:userId,id}});
    expect(db.recoveryReviewCase.findMany).not.toHaveBeenCalled();
  });
  test('automatic sweep is bounded and returns a stable cursor',async()=>{
    db.recoveryReviewCase.findMany.mockResolvedValue(Array.from({length:25},()=>row));
    expect(await service.reconcile(user)).toMatchObject({nextCursor:id,items:expect.any(Array)});
    await expect(service.reconcile(user)).rejects.toMatchObject({status:429,response:expect.objectContaining({retryAfterSeconds:expect.any(Number)})});
    expect(db.recoveryReviewCase.findMany).toHaveBeenCalledTimes(1);
  });
  test('changed registered evidence does not get confirmed by the sweep',async()=>{
    db.cashMovement.findFirst.mockResolvedValueOnce({id:'movement',userId,sessionId,type:'IN',amount:new Prisma.Decimal(7)}).mockResolvedValueOnce(null);
    await expect(service.reconcile(user)).rejects.toBeInstanceOf(ConflictException);
    expect(db.recoveryReviewCase.updateMany).not.toHaveBeenCalled();
  });
  test('aged absent attempt closes only after a locked reread and yields typed proof',async()=>{
    db.recoveryReviewEvent.findFirst.mockResolvedValue({kind:'AUTO_CLOSE_CAPABLE'});
    process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED='true';
    row.actionType='sales.create';row.createdAt=new Date(Date.now()-3*3600000-1000);
    const result=await service.reconcile(user);
    expect(result.items[0]).toMatchObject({status:'RESOLVED_UNREGISTERED',financiallyConfirmed:false,
      retryFinancialOperation:false,needsIntervention:false,registrationClosure:{mechanism:'sale-request-closure-v1',
        companyId,sourceUserId:userId,clientRequestId:'one',expectedTotalSold:7,lateSubmissionBlocked:true}});
    expect(db.$queryRaw).toHaveBeenCalledTimes(1);
    expect(db.sale.findFirst).toHaveBeenCalledTimes(2);
    expect(db.recoveryReviewEvent.create).toHaveBeenCalledWith(expect.objectContaining({data:expect.objectContaining({kind:'AUTO_UNREGISTERED_CLOSED'})}));
  });
  test.each(['young','escalated','missing-amount','movement','legacy-whitespace'])('automatic closure retains %s evidence',async(kind)=>{
    process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED='true';
    row.actionType='sales.create';row.createdAt=new Date(Date.now()-4*3600000);
    if(kind==='young')row.createdAt=new Date(Date.now()-2*3600000);
    if(kind==='escalated')row.status='REVIEWING';
    if(kind==='missing-amount')row.expectedAmount=null;
    if(kind==='movement')db.cashMovement.findFirst.mockResolvedValue({id:'money-evidence'});
    if(kind==='legacy-whitespace')row.operationId=' one ';
    expect((await service.reconcile(user)).items[0].status).toBe(row.status);
    expect(db.recoveryReviewCase.updateMany).not.toHaveBeenCalled();
  });
  test('sale committed before the locked reread prevents a negative closure',async()=>{
    db.recoveryReviewEvent.findFirst.mockResolvedValue({kind:'AUTO_CLOSE_CAPABLE'});
    process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED='true';
    row.actionType='sales.create';row.createdAt=new Date(Date.now()-4*3600000);
    db.sale.findFirst.mockResolvedValueOnce(null).mockResolvedValue({id:'committed',userId,totalSold:new Prisma.Decimal(7),cashSessionId:sessionId});
    expect((await service.reconcile(user)).items[0].status).toBe('OPEN');
    expect(db.recoveryReviewCase.updateMany).not.toHaveBeenCalled();
  });
  test('time-bounded sweep resumes from the last processed identity, not the last fetched',async()=>{
    let now=Date.now();const clock=jest.spyOn(Date,'now').mockImplementation(()=>now);
    const second={...row,id:'55555555-5555-4555-8555-555555555555'};
    db.recoveryReviewCase.findMany.mockResolvedValue([row,second]);
    const check=jest.spyOn(service as any,'confirmRegistered').mockImplementation(async()=>{now+=9000;return {...row,expectedAmount:7};});
    try{
      const result=await service.reconcile(user);expect(result.items).toHaveLength(1);expect(result.nextCursor).toBe(id);
      expect(check).toHaveBeenCalledTimes(1);
    }finally{clock.mockRestore();}
  });
});
