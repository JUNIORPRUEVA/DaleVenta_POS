import { BadRequestException, ConflictException, ForbiddenException, HttpException, Injectable, NotFoundException } from '@nestjs/common';
import { Prisma, RecoveryReviewCase } from '@prisma/client';
import { createHash } from 'node:crypto';
import { requireTenant, TenantUser } from '../auth/tenant-context';
import { PrismaService } from '../prisma/prisma.service';
import { RecoveryDecisionDto, SubmitRecoveryReviewDto } from './recovery-review.dto';
import { lockSaleRegistration, REQUEST_CLOSURE_MECHANISM, UNREGISTERED_REQUEST_STATUS } from './sale-request-registration';

const UUID=/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const RESOLVED=['RESOLVED_REGISTERED','RESOLVED_NOT_PERFORMED',UNREGISTERED_REQUEST_STATUS];
const AUTO_CLOSE_AFTER_MS=3*60*60*1000;
@Injectable()
export class RecoveryReviewService {
  private readonly polling = new Map<string,number>();
  constructor(private readonly prisma:PrismaService) {}
  /** Reconcile persisted cases even after the original device retired its journal.
   * Cashiers can trigger evidence-only checks of their own cases, never decisions.
   */
  async reconcile(user:TenantUser,cursor?:string) {
    const where=this.ownerWhere(user);
    const key=`${where.companyId}:${user.id}`;
    const now=Date.now();
    const after=this.polling.get(key)??0;
    if(after>now)throw new HttpException({message:'La comprobación continúa automáticamente.',retryAfterSeconds:Math.ceil((after-now)/1000)},429);
    if(cursor&&!UUID.test(cursor))throw new BadRequestException('La página de revisiones no es válida.');
    if(cursor&&!await this.prisma.recoveryReviewCase.findFirst({where:{...where,id:cursor}})){
      throw new NotFoundException('No encontramos la revisión solicitada.');
    }
    this.polling.set(key,now+15_000);
    if(this.polling.size>1000)for(const [owner,deadline] of this.polling)if(deadline<=now)this.polling.delete(owner);
    // Confirming the previous page removes its cursor from the OPEN predicate.
    // Explicit keyset comparison avoids Prisma skipping the next unresolved row.
    const rows=await this.prisma.recoveryReviewCase.findMany({where:{...where,status:{notIn:RESOLVED},...(cursor?{id:{gt:cursor}}:{})},
      orderBy:{id:'asc'},take:25});
    const items=[];
    const deadline=Date.now()+8000;
    for(const row of rows){
      if(items.length>0&&Date.now()>=deadline)break;
      items.push(await this.confirmRegistered(user,row));
    }
    return {items,nextCursor:(items.length<rows.length||rows.length===25)?items[items.length-1].id:null};
  }
  private requireAdmin(user:TenantUser) {
    if(user.role!=='ADMIN')throw new ForbiddenException('Solo el administrador puede abrir el Centro de recuperación.');
  }
  private ownerWhere(user:TenantUser) {
    return {companyId:requireTenant(user),...(user.role==='ADMIN'?{}:{sourceUserId:user.id})};
  }
  private sanitize(value:Record<string,unknown>):Prisma.InputJsonObject {
    const result:Record<string,Prisma.InputJsonValue>={};
    for(const key of ['clientRequestId','operationId','clientSessionId','sessionId','originCashSessionId','expectedTotalSold',
      'openingAmount','closingAmount','amount','type','movementType','paymentMethod','saleOccurredAt','occurredAt','createdAt','openedAt']) {
      const input=value[key];
      if(typeof input==='string'&&input.length<=1000)result[key]=input;
      else if(typeof input==='number'&&Number.isFinite(input))result[key]=input;
      else if(typeof input==='boolean')result[key]=input;
    }
    if(JSON.stringify(result).length>16000)throw new BadRequestException('El resumen de la incidencia supera el tamaño permitido.');
    return result;
  }
  private dto(row:RecoveryReviewCase) {
    return {...row,expectedAmount:row.expectedAmount?.toNumber()??null,
      financiallyConfirmed:row.status==='RESOLVED_REGISTERED',
      ...(row.status===UNREGISTERED_REQUEST_STATUS?{registrationClosure:this.closureProof(row)}:{}),
      needsIntervention:!RESOLVED.includes(row.status),retryFinancialOperation:false};
  }
  private closureProof(row:RecoveryReviewCase) {
    return {mechanism:REQUEST_CLOSURE_MECHANISM,companyId:row.companyId,sourceUserId:row.sourceUserId,
      clientRequestId:row.operationId,expectedTotalSold:row.expectedAmount?.toNumber()??null,
      closedAt:row.updatedAt.toISOString(),lateSubmissionBlocked:true};
  }
  private async get(user:TenantUser,id:string) {
    this.requireAdmin(user);
    if(!UUID.test(id))throw new NotFoundException('No encontramos la revisión solicitada.');
    const row=await this.prisma.recoveryReviewCase.findFirst({where:{...this.ownerWhere(user),id}});
    if(!row)throw new NotFoundException('No encontramos la revisión solicitada.');
    return row;
  }
  async list(user:TenantUser,cursor?:string) {
    this.requireAdmin(user);
    const where=this.ownerWhere(user);
    if(cursor&&!UUID.test(cursor))throw new BadRequestException('La página de revisiones no es válida.');
    // Verify the cursor belongs to the caller's scope before pagination.
    if(cursor)await this.get(user,cursor);
    const rows=await this.prisma.recoveryReviewCase.findMany({where,orderBy:{id:'asc'},take:100,
      ...(cursor?{cursor:{id:cursor},skip:1}:{})});
    return {items:rows.map(row=>this.dto(row)),nextCursor:rows.length===100?rows[rows.length-1].id:null};
  }
  async detail(user:TenantUser,id:string) {
    const row=await this.get(user,id);
    const events=await this.prisma.recoveryReviewEvent.findMany({where:{companyId:row.companyId,caseId:row.id},orderBy:[{createdAt:'asc'},{id:'asc'}]});
    return {...this.dto(row),events};
  }
  async submit(user:TenantUser,input:SubmitRecoveryReviewDto,supportsAutoClosure=false) {
    const companyId=requireTenant(user);
    const payloadSummary=this.sanitize(input.payloadSummary);
    const identity=input.actionType==='sales.create'?payloadSummary.clientRequestId:
      input.actionType==='cash.movement'?payloadSummary.operationId:
      input.actionType==='cash.open'?payloadSummary.clientSessionId:payloadSummary.sessionId;
    const supplied=input.actionType==='cash.open'?input.operationId.replace(/^cash\.open:/,''):
      input.actionType==='cash.close'?input.operationId.replace(/^cash\.close:/,''):input.operationId;
    if(identity!==undefined&&identity!==supplied)throw new BadRequestException('La identidad de la incidencia no coincide con su operación original.');
    const summaryAmount=input.actionType==='sales.create'?payloadSummary.expectedTotalSold:
      input.actionType==='cash.open'?payloadSummary.openingAmount:
      input.actionType==='cash.close'?payloadSummary.closingAmount:payloadSummary.amount;
    if(summaryAmount!==undefined&&input.expectedAmount!==undefined&&Number(summaryAmount)!==input.expectedAmount){
      throw new BadRequestException('El importe esperado no coincide con la operación original.');
    }
    const summarySession=payloadSummary.sessionId??payloadSummary.originCashSessionId??payloadSummary.clientSessionId;
    if(summarySession!==undefined&&input.originalSessionId!==undefined&&summarySession!==input.originalSessionId){
      throw new BadRequestException('El turno de la incidencia no coincide con su operación original.');
    }
    const snapshotHash=createHash('sha256').update(JSON.stringify({
      sourceActionId:input.sourceActionId,actionType:input.actionType,operationId:input.operationId,
      originalSessionId:input.originalSessionId??null,expectedAmount:input.expectedAmount??null,payloadSummary,
    })).digest('hex');
    const where={companyId,sourceUserId:user.id,actionType:input.actionType,operationId:input.operationId};
    const reuse=async(row:RecoveryReviewCase)=>{
      if(row.snapshotHash!==snapshotHash)throw new ConflictException('Ya existe una revisión de esta operación con datos diferentes. Conserva ambas evidencias y solicita revisión.');
      if(supportsAutoClosure)await this.markClosureCapability(user,row);
      return this.confirmRegistered(user,row);
    };
    const existing=await this.prisma.recoveryReviewCase.findFirst({where});
    if(existing)return reuse(existing);
    try {
      const row=await this.prisma.$transaction(async tx=>{
        const created=await tx.recoveryReviewCase.create({data:{...where,sourceActionId:input.sourceActionId,
          originalSessionId:input.originalSessionId,expectedAmount:input.expectedAmount,
          snapshotHash,payloadSummary}});
        await tx.recoveryReviewEvent.create({data:{companyId,caseId:created.id,actorUserId:user.id,
          actorRole:String(user.role),kind:'SUBMITTED',caseVersion:created.version}});
        return created;
      });
      return reuse(row);
    }catch(error){
      if(error instanceof Prisma.PrismaClientKnownRequestError&&error.code==='P2002'){
        const winner=await this.prisma.recoveryReviewCase.findFirst({where});
        if(winner)return reuse(winner);
      }
      throw error;
    }
  }
  private async markClosureCapability(user:TenantUser,row:RecoveryReviewCase) {
    if(row.actionType!=='sales.create'||row.sourceUserId!==user.id||row.companyId!==requireTenant(user))return;
    const capable=await this.prisma.recoveryReviewEvent.findFirst({where:{companyId:row.companyId,caseId:row.id,
      actorUserId:user.id,kind:'AUTO_CLOSE_CAPABLE'}});
    if(!capable)await this.prisma.recoveryReviewEvent.create({data:{companyId:row.companyId,caseId:row.id,
      actorUserId:user.id,actorRole:String(user.role),kind:'AUTO_CLOSE_CAPABLE',caseVersion:row.version}});
  }
  /** An online attempt can become an offline journal under the same financial
   * identity. Do not replace its immutable original snapshot to inspect closure.
   */
  async reconcileRegistration(user:TenantUser,requestId:string,input:SubmitRecoveryReviewDto,supportsAutoClosure=false) {
    const companyId=requireTenant(user);
    if(input.actionType!=='sales.create'||input.operationId!==requestId||requestId!==requestId.trim()||!requestId||requestId.length>200){
      throw new BadRequestException('La identidad original de la venta no es válida.');
    }
    const row=await this.prisma.recoveryReviewCase.findFirst({where:{companyId,sourceUserId:user.id,
      actionType:'sales.create',operationId:requestId}});
    if(!row)throw new NotFoundException('No encontramos la revisión original.');
    if(typeof input.expectedAmount!=='number'||!Number.isFinite(input.expectedAmount)||row.expectedAmount===null||row.expectedAmount.minus(input.expectedAmount).abs().gt('0.005')||
        (input.originalSessionId??null)!==row.originalSessionId){
      throw new ConflictException('El importe o turno no coincide con la operación original. Se conserva para revisión.');
    }
    if(supportsAutoClosure)await this.markClosureCapability(user,row);
    if(supportsAutoClosure&&process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED==='true'&&row.status==='RESOLVED_NOT_PERFORMED') {
      // Old manual withdrawals predate the guard. Never manufacture a negative
      // proof from their status alone: verify absence again under the shared lock.
      return this.prisma.$transaction(async tx=>{
        await lockSaleRegistration(tx,companyId,requestId);
        const current=await tx.recoveryReviewCase.findFirst({where:{companyId,sourceUserId:user.id,id:row.id}});
        if(!current)throw new NotFoundException('No encontramos la revisión original.');
        if(current.status!=='RESOLVED_NOT_PERFORMED'||current.snapshotHash!==row.snapshotHash||
            (await this.registered(current,tx)).exists)return this.dto(current);
        return {...this.dto(current),registrationClosure:this.closureProof(current)};
      },{isolationLevel:Prisma.TransactionIsolationLevel.ReadCommitted});
    }
    return this.confirmRegistered(user,row);
  }
  private async confirmRegistered(user:TenantUser,row:RecoveryReviewCase) {
    if(RESOLVED.includes(row.status))return this.dto(row);
    const found=await this.registered(row);
    if(!found.exact||!found.id)return found.exists?this.dto(row):this.closeUnregistered(user,row);
    try {
      return await this.transition(user,row,'RESOLVED_REGISTERED','AUTO_REGISTERED_VERIFIED',undefined,undefined,found.id);
    } catch(error) {
      if(error instanceof ConflictException || (error instanceof Prisma.PrismaClientKnownRequestError && error.code==='P2034')) {
        const latest=await this.prisma.recoveryReviewCase.findFirst({where:{id:row.id,...this.ownerWhere(user)}});
        if(latest?.status==='RESOLVED_REGISTERED' && latest.snapshotHash===row.snapshotHash && latest.registeredEntityId===found.id)return this.dto(latest);
      }
      throw error;
    }
  }
  private async closeUnregistered(user:TenantUser,row:RecoveryReviewCase) {
    const eligible=(value:RecoveryReviewCase)=>process.env.RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED==='true'&&
      value.actionType==='sales.create'&&value.status==='OPEN'&&
      value.operationId.length>0&&value.operationId===value.operationId.trim()&&
      value.expectedAmount!==null&&value.expectedAmount.gte(0)&&
      value.createdAt instanceof Date&&Date.now()-value.createdAt.getTime()>=AUTO_CLOSE_AFTER_MS;
    if(!eligible(row))return this.dto(row);
    return this.prisma.$transaction(async tx=>{
      await lockSaleRegistration(tx,row.companyId,row.operationId);
      const current=await tx.recoveryReviewCase.findFirst({where:{...this.ownerWhere(user),id:row.id}});
      if(!current)throw new NotFoundException('No encontramos la revisión solicitada.');
      if(!eligible(current)||current.snapshotHash!==row.snapshotHash)return this.dto(current);
      // A new administrator must not close an old cashier app's identity before
      // that source app can consume the proof and advance its ticket revision.
      const capable=await tx.recoveryReviewEvent.findFirst({where:{companyId:current.companyId,caseId:current.id,
        actorUserId:current.sourceUserId,kind:'AUTO_CLOSE_CAPABLE'}});
      if(!capable)return this.dto(current);
      // Read after acquiring the same transaction lock used by POST /sales.
      // This is proof of registration absence; it says nothing about bank/cash receipt.
      if((await this.registered(current,tx)).exists)return this.dto(current);
      const changed=await tx.recoveryReviewCase.updateMany({where:{id:current.id,companyId:current.companyId,
        version:current.version,status:'OPEN'},data:{status:UNREGISTERED_REQUEST_STATUS,version:{increment:1}}});
      if(changed.count!==1)throw new ConflictException('La revisión cambió durante el cierre automático.');
      await tx.recoveryReviewEvent.create({data:{companyId:current.companyId,caseId:current.id,
        actorUserId:user.id,actorRole:String(user.role),kind:'AUTO_UNREGISTERED_CLOSED',caseVersion:current.version+1,
        note:'Identidad cerrada sin registro. No se afirma ausencia de pago externo ni se autoriza repetirlo.'}});
      const closed=await tx.recoveryReviewCase.findFirst({where:{id:current.id,companyId:current.companyId}});
      if(!closed)throw new NotFoundException('No encontramos la revisión actualizada.');
      return this.dto(closed);
    },{isolationLevel:Prisma.TransactionIsolationLevel.ReadCommitted});
  }
  private async registered(row:RecoveryReviewCase,db:Prisma.TransactionClient|PrismaService=this.prisma) {
    const scope={companyId:row.companyId};
    const amount=row.expectedAmount;
    const summary=row.payloadSummary as Record<string,unknown>;
    const matches=(value:Prisma.Decimal|null|undefined)=>amount!==null&&value!=null&&value.minus(amount).abs().lte(0.005);
    if(row.actionType==='sales.create'){
      const sale=await db.sale.findFirst({where:{...scope,clientRequestId:row.operationId},select:{id:true,userId:true,totalSold:true,cashSessionId:true}});
      // A movement without its sale is contradictory evidence, never absence.
      const movement=sale?null:await db.cashMovement.findFirst({where:{...scope,operationId:row.operationId},select:{id:true}});
      return {exists:!!sale||!!movement,id:sale?.id,exact:!!sale&&sale.userId===row.sourceUserId&&matches(sale.totalSold)&&
        (!row.originalSessionId||sale.cashSessionId===row.originalSessionId)};
    }
    if(row.actionType==='cash.movement'){
      const movement=await db.cashMovement.findFirst({where:{...scope,operationId:row.operationId},
        select:{id:true,userId:true,amount:true,sessionId:true,type:true}});
      return {exists:!!movement,id:movement?.id,exact:!!movement&&movement.userId===row.sourceUserId&&
        matches(movement.amount)&&!!row.originalSessionId&&movement.sessionId===row.originalSessionId&&movement.type===summary.type};
    }
    const id=row.originalSessionId??String(summary.clientSessionId??'');
    if(!UUID.test(id))return {exists:false,exact:false,id:undefined};
    const session=await db.cashSession.findFirst({where:{...scope,id},select:{id:true,openedByUserId:true,closedByUserId:true,status:true,closedAt:true,initialAmount:true,closingAmount:true}});
    const close=row.actionType==='cash.close';
    const exists=!!session&&(!close||session.status==='CLOSED'||session.closedAt!=null);
    return {exists,id:session?.id,exact:exists&&!!session&&(close?session.closedByUserId:session.openedByUserId)===row.sourceUserId&&
      (close?session.status==='CLOSED'&&matches(session.closingAmount):matches(session.initialAmount))};
  }
  async verify(user:TenantUser,id:string) {
    const row=await this.get(user,id);
    if(RESOLVED.includes(row.status))return this.dto(row);
    const found=await this.registered(row);
    if(!found.exact||!found.id){
      const result=found.exists?this.dto(row):await this.closeUnregistered(user,row);
      return {...result,...(!RESOLVED.includes(result.status)?{verification:found.exists?'MISMATCH':'NOT_FOUND'}:{})};
    }
    return this.transition(user,row,'RESOLVED_REGISTERED','REGISTERED_VERIFIED',undefined,undefined,found.id);
  }
  async decide(user:TenantUser,id:string,input:RecoveryDecisionDto) {
    if(user.role!=='ADMIN')throw new ForbiddenException('Solo el administrador de la empresa puede resolver esta revisión.');
    const row=await this.get(user,id);
    if(row.version!==input.expectedVersion||RESOLVED.includes(row.status))throw new ConflictException('La revisión cambió. Actualiza su estado antes de decidir.');
    if(input.decision==='NOT_PERFORMED'){
      const found=await this.registered(row);
      if(found.exists)throw new ConflictException('Existe un registro relacionado. No puedes declarar que no se realizó; comprueba la operación o continúa la revisión.');
    }
    return this.transition(user,row,input.decision==='NOT_PERFORMED'?'RESOLVED_NOT_PERFORMED':'REVIEWING',
      input.decision,input.note,input.evidenceReference);
  }
  private async transition(user:TenantUser,row:RecoveryReviewCase,status:string,kind:string,note?:string,evidenceReference?:string,registeredEntityId?:string) {
    const withdrawSale=kind==='NOT_PERFORMED'&&row.actionType==='sales.create';
    return this.prisma.$transaction(async tx=>{
      if(withdrawSale)await lockSaleRegistration(tx,row.companyId,row.operationId);
      if(kind==='REGISTERED_VERIFIED'||kind==='AUTO_REGISTERED_VERIFIED'){
        const found=await this.registered(row,tx);
        if(!found.exact||found.id!==registeredEntityId)throw new ConflictException('El registro cambió durante la comprobación. Conserva la incidencia.');
      }
      if(kind==='NOT_PERFORMED'&&(await this.registered(row,tx)).exists){
        throw new ConflictException('Se encontró un registro mientras revisabas la incidencia. Actualiza antes de decidir.');
      }
      const changed=await tx.recoveryReviewCase.updateMany({where:{id:row.id,companyId:requireTenant(user),version:row.version,
        status:{notIn:RESOLVED}},data:{status,version:{increment:1},...(registeredEntityId?{registeredEntityId}:{})}});
      if(changed.count!==1)throw new ConflictException('Otra persona actualizó la revisión. Recarga antes de continuar.');
      await tx.recoveryReviewEvent.create({data:{companyId:row.companyId,caseId:row.id,actorUserId:user.id,
        actorRole:String(user.role),kind,note,evidenceReference,caseVersion:row.version+1}});
      const updated=await tx.recoveryReviewCase.findFirst({where:{companyId:row.companyId,id:row.id}});
      if(!updated)throw new NotFoundException('No encontramos la revisión actualizada.');
      return this.dto(updated);
    },{isolationLevel:withdrawSale?Prisma.TransactionIsolationLevel.ReadCommitted:Prisma.TransactionIsolationLevel.Serializable});
  }
}
