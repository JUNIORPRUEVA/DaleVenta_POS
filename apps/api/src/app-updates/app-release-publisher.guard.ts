import { CanActivate, ExecutionContext, ForbiddenException, Injectable } from "@nestjs/common";
import { ConfigService } from "@nestjs/config";
import { Role } from "@prisma/client";

/** Platform release administration is separate from administering a business. */
@Injectable()
export class AppReleasePublisherGuard implements CanActivate {
  constructor(private readonly config: ConfigService) {}

  canActivate(context: ExecutionContext): boolean {
    const user = context.switchToHttp().getRequest().user as
      { id?: unknown; role?: unknown } | undefined;
    const configured = this.config.get<unknown>("APP_RELEASE_PUBLISHER_USER_IDS");
    const allowed = typeof configured === "string"
      ? configured.split(",").map((id) => id.trim()).filter(Boolean) : [];
    if (user?.role === Role.ADMIN && typeof user.id === "string" &&
        user.id.length > 0 && !allowed.includes("*") && allowed.includes(user.id)) {
      return true;
    }
    throw new ForbiddenException({
      code: "APP_RELEASE_PUBLISHER_REQUIRED",
      message: "Esta acción está reservada a los publicadores autorizados de FullPOS.",
    });
  }
}
