import { ExecutionContext, ForbiddenException } from "@nestjs/common";
import { ConfigService } from "@nestjs/config";
import { Role } from "@prisma/client";
import { AppReleasePublisherGuard } from "./app-release-publisher.guard";

const publisherId = "4fcf6a04-a34b-4eb7-8667-c524bf1d9ec1";
function authorize(configured: unknown, user?: unknown) {
  const guard = new AppReleasePublisherGuard({get: () => configured} as unknown as ConfigService);
  return guard.canActivate({switchToHttp: () => ({getRequest: () => ({
    user, headers: {"x-publisher-user-id": publisherId},
    body: {userId: publisherId},
  })})} as unknown as ExecutionContext);
}

describe("AppReleasePublisherGuard", () => {
  it.each([undefined, null, "", "  , ", [], {id: publisherId}, "*", `${publisherId},*`])(
    "denies a missing/malformed/wildcard publisher configuration (%p)", (configured) => {
      expect(() => authorize(configured, {id: publisherId, role: Role.ADMIN})).toThrow(ForbiddenException);
    });
  it.each([undefined, {}, {id: publisherId, role: Role.CAJERO},
    {id: "customer-admin", role: Role.ADMIN}, {id: `${publisherId}-extra`, role: Role.ADMIN},
    {id: {toString: () => publisherId}, role: Role.ADMIN}])(
    "denies unapproved principals regardless of request hints (%p)", (user) => {
      expect(() => authorize(publisherId, user)).toThrow(ForbiddenException);
    });
  it("allows an exact authenticated ADMIN identity in a trimmed comma-separated list", () => {
    expect(authorize(`other, ${publisherId} , `, {id: publisherId, role: Role.ADMIN})).toBe(true);
  });
  it("returns a stable denial without revealing the configured identities", () => {
    try { authorize(publisherId, {id: "customer-admin", role: Role.ADMIN}); }
    catch (error) {
      expect((error as ForbiddenException).getResponse()).toEqual({
        code: "APP_RELEASE_PUBLISHER_REQUIRED",
        message: "Esta acción está reservada a los publicadores autorizados de FullPOS.",
      });
      return;
    }
    throw new Error("Unexpected authorization");
  });
});
