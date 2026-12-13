import 'pending_sync_action.dart';

/// Proof of a closed registration identity, never proof of a failed payment.
bool matchesSaleRegistrationClosure(Object? value, {required String companyId,
    required String sourceUserId, required String operationId, required num? expectedAmount}) {
  if (value is! Map || expectedAmount == null || !expectedAmount.isFinite) return false;
  final recorded=value['expectedTotalSold'];
  return value['mechanism']=='sale-request-closure-v1' && value['companyId']==companyId &&
      value['sourceUserId']==sourceUserId && value['clientRequestId']==operationId &&
      value['lateSubmissionBlocked']==true && recorded is num && recorded.isFinite &&
      (recorded-expectedAmount).abs()<=0.005 && DateTime.tryParse('${value['closedAt']}')!=null;
}

bool isClosedUnregisteredAttempt(PendingSyncAction action) {
  final expected=action.payload['expectedTotalSold'];
  final amount=expected is num?expected:num.tryParse('$expected');
  return action.status=='review_resolved' && action.payload['recoveryReviewStatus']=='RESOLVED_UNREGISTERED' &&
      (action.type=='sales.attempt'||action.type=='sales.create') &&
      matchesSaleRegistrationClosure(action.payload['registrationClosure'],companyId:action.companyId??'',
        sourceUserId:action.userId??'',operationId:action.idempotencyKey??action.payload['clientRequestId']?.toString()??'',expectedAmount:amount);
}

bool isWithdrawnSaleRegistration(PendingSyncAction action) {
  final reviewId=action.payload['recoveryReviewId'];
  return action.status=='review_resolved' && (action.type=='sales.attempt'||action.type=='sales.create') &&
      reviewId is String && reviewId.trim().isNotEmpty &&
      (action.payload['recoveryReviewStatus']=='RESOLVED_NOT_PERFORMED'||isClosedUnregisteredAttempt(action));
}
