import { BadRequestException } from '@nestjs/common';
import { Prisma, Role } from '@prisma/client';
import { CashService } from './cash.service';

describe('Cash opening reconciliation is exact, scoped and read-only', () => {
  const id = '11111111-1111-4111-8111-111111111111';
  const user = { id: 'cashier', companyId: 'company-a', role: Role.CAJERO };
  const session = { id, openedByUserId: user.id, companyId: user.companyId,
    initialAmount: new Prisma.Decimal(7), openedAt: new Date(), closedAt: null,
    cashboxDailyId: null, userName: 'Fixture', businessDate: '2026-12-12', status: 'OPEN' };
  let db: any, service: CashService;
  beforeEach(() => {
    db = {cashSession: {findFirst: jest.fn(async () => session), findMany: jest.fn(async () => [session])}};
    service = new CashService(db, {} as any);
  });
  test('recovers the original open identity and amount without opening another', async () => {
    expect(await service.reconcileOpening(user, id, 7)).toMatchObject({status:'CONFIRMED_OPEN', matchesExpected:true,
      companyId:user.companyId, userId:user.id, session:{shiftId:id, userId:user.id, openingAmount:7}});
    expect(db.cashSession.findFirst).toHaveBeenCalledWith({where:{id,companyId:user.companyId,openedByUserId:user.id}});
    expect(Object.keys(db.cashSession).sort()).toEqual(['findFirst','findMany']);
  });
  test('recognizes a closed original opening', async () => {
    db.cashSession.findFirst.mockResolvedValue({...session,status:'CLOSED',closedAt:new Date()});
    expect(await service.reconcileOpening(user,id,7)).toMatchObject({status:'CONFIRMED_CLOSED',matchesExpected:true});
  });
  test('does not accept an amount mismatch', async () => {
    expect(await service.reconcileOpening(user,id,8)).toMatchObject({status:'MISMATCH',matchesExpected:false});
  });
  test('missing identity never means financially rejected, even for an administrator', async () => {
    db.cashSession.findFirst.mockResolvedValue(null);
    db.cashSession.findMany.mockResolvedValue([]);
    expect(await service.reconcileOpening({...user,role:Role.ADMIN},id,7)).toMatchObject({status:'NOT_FOUND',matchesExpected:false,currentSession:null});
    expect(db.cashSession.findFirst.mock.calls[0][0].where).toEqual({id,companyId:user.companyId,openedByUserId:user.id});
    expect(db.cashSession.findMany.mock.calls[0][0].where).toEqual({companyId:user.companyId,openedByUserId:user.id,status:'OPEN',closedAt:null});
  });
  test('an existing own shift can be returned without confirming a different attempt', async () => {
    db.cashSession.findFirst.mockResolvedValue(null);
    db.cashSession.findMany.mockResolvedValue([{...session,id:'another'}]);
    expect(await service.reconcileOpening(user,id,7)).toMatchObject({status:'NOT_FOUND',matchesExpected:false,currentSession:{shiftId:'another'}});
    db.cashSession.findMany.mockResolvedValue([session,session]);
    expect((await service.reconcileOpening(user,id,7)).currentSession).toBeNull();
  });
  test('multiple open shifts remain blocked even when the original identity and amount match', async()=>{
    db.cashSession.findMany.mockResolvedValue([session,{...session,id:'second'}]);
    expect(await service.reconcileOpening(user,id,7)).toMatchObject({status:'REQUIRES_REVIEW',matchesExpected:false,currentSession:null});
  });
  test('a closed original returns the verified new active shift without replacing its identity',async()=>{
    db.cashSession.findFirst.mockResolvedValue({...session,status:'CLOSED',closedAt:new Date()});
    db.cashSession.findMany.mockResolvedValue([{...session,id:'new-shift'}]);
    expect(await service.reconcileOpening(user,id,7)).toMatchObject({status:'CONFIRMED_CLOSED',currentSession:{shiftId:'new-shift'}});
  });
  test('an opening changed between evidence reads remains uncertain',async()=>{
    db.cashSession.findMany.mockResolvedValue([]);
    expect(await service.reconcileOpening(user,id,7)).toMatchObject({status:'UNKNOWN'});
  });
  test.each([NaN,Infinity,-1])('invalid original amount %s is rejected before querying', async amount => {
    await expect(service.reconcileOpening(user,id,amount)).rejects.toBeInstanceOf(BadRequestException);
    expect(db.cashSession.findFirst).not.toHaveBeenCalled();
  });
  test('invalid identity is rejected', async () => {
    await expect(service.reconcileOpening(user,'bad',7)).rejects.toBeInstanceOf(BadRequestException);
  });
});
