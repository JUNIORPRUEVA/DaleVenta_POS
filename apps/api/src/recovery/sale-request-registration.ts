import { ConflictException } from '@nestjs/common';
import { Prisma } from '@prisma/client';

export const UNREGISTERED_REQUEST_STATUS = 'RESOLVED_UNREGISTERED';
export const REQUEST_CLOSURE_MECHANISM = 'sale-request-closure-v1';

/** Shared by sale creation and negative reconciliation. The lock is held until
 * the enclosing PostgreSQL transaction commits/rolls back, across API instances.
 */
export async function lockSaleRegistration(tx:Prisma.TransactionClient,companyId:string,requestId:string) {
  const key=`sale-registration:${companyId}:${requestId}`;
  await tx.$queryRaw`SELECT pg_advisory_xact_lock(hashtext(${key}))::text AS locked`;
}

export async function assertSaleRegistrationOpen(tx:Prisma.TransactionClient,companyId:string,sourceUserId:string,requestId:string) {
  const closed=await tx.recoveryReviewCase.findFirst({where:{companyId,sourceUserId,actionType:'sales.create',
    operationId:requestId,status:{in:[UNREGISTERED_REQUEST_STATUS,'RESOLVED_NOT_PERFORMED']}},select:{id:true}});
  if(closed)throw new ConflictException({code:'SALE_ATTEMPT_CLOSED_UNREGISTERED',
    message:'Este intento se cerró sin registrar una venta. Conservamos su evidencia. Revisa el pago y utiliza un intento nuevo si corresponde.'});
}
