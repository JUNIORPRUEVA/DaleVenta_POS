import {
  Body,
  BadRequestException,
  Controller,
  Get,
  Param,
  Post,
  ParseUUIDPipe,
  Query,
  Req,
  UseGuards,
} from '@nestjs/common';
import { AuthGuard } from '@nestjs/passport';
import { Role } from '@prisma/client';
import { Request } from 'express';
import { Roles } from '../auth/roles.decorator';
import { RolesGuard } from '../auth/roles.guard';
import { financialMetadataFromRequest } from '../common/financial-legacy-compat';
import { CashService } from './cash.service';
import {
  AdminCloseCashSessionDto,
  CloseCashSessionDto,
  CreateCashMovementDto,
  OpenCashSessionDto,
} from './dto/cash.dto';

const CASH_ROLES = [
  Role.ADMIN,
  Role.CAJERO,
  Role.ASISTENTE,
  Role.VENDEDOR,
] as const;

@UseGuards(AuthGuard('jwt'), RolesGuard)
@Roles(...CASH_ROLES)
@Controller('cash')
export class CashController {
  constructor(private readonly cash: CashService) {}

  @Get('state')
  state(@Req() req: Request) {
    return this.cash.gateState(req.user as { id: string; role: Role });
  }

  @Get('opening-attempts/:id')
  openingAttempt(@Req() req: Request, @Param('id', new ParseUUIDPipe()) id: string,
    @Query('openingAmount') openingAmount: string) {
    if(typeof openingAmount !== 'string' || !/^\d+(\.\d{1,2})?$/.test(openingAmount)) {
      throw new BadRequestException('Indica el importe original de la apertura con un máximo de dos decimales.');
    }
    return this.cash.reconcileOpening(req.user as { id: string; role: Role }, id, Number(openingAmount));
  }

  @Post('sessions/open')
  open(@Req() req: Request, @Body() dto: OpenCashSessionDto) {
    dto.deviceFingerprint ??= this.headerValue(req, 'x-client-device-id');
    return this.cash.startSession(req.user as { id: string; role: Role }, dto);
  }

  @Post('sessions/close')
  close(@Req() req: Request, @Body() dto: CloseCashSessionDto) {
    return this.cash.closeSession(req.user as { id: string; role: Role }, dto);
  }

  @Get('summary')
  summary(@Req() req: Request) {
    return this.cash.summary(req.user as { id: string; role: Role });
  }

  @Get('movements')
  movements(@Req() req: Request) {
    return this.cash.movements(req.user as { id: string; role: Role });
  }

  @Get('movements/history')
  movementHistory(@Req() req: Request, @Query() query: Record<string, string>) {
    return this.cash.movementHistory(
      req.user as { id: string; role: Role },
      query,
    );
  }

  @Post('movements')
  addMovement(@Req() req: Request, @Body() dto: CreateCashMovementDto) {
    return this.cash.addMovement(
      req.user as { id: string; role: Role },
      dto,
      financialMetadataFromRequest(req),
    );
  }

  @Get('sessions/closed')
  closedSessions(@Req() req: Request, @Query() query: Record<string, string>) {
    return this.cash.closedSessions(
      req.user as { id: string; role: Role },
      query,
    );
  }

  /** Turnos abiertos cuya vigencia de 24 horas venció (sólo ADMIN). */
  @Get('sessions/stale')
  @Roles(Role.ADMIN)
  staleSessions(@Req() req: Request) {
    return this.cash.staleSessions(req.user as { id: string; role: Role });
  }

  /**
   * Cierre administrativo de un turno ajeno (sólo ADMIN).
   *
   * Declarado ANTES de `sessions/:id` para que la ruta literal no sea capturada
   * por el parámetro.
   */
  @Post('sessions/:id/admin-close')
  @Roles(Role.ADMIN)
  adminClose(
    @Req() req: Request,
    @Param('id') id: string,
    @Body() dto: AdminCloseCashSessionDto,
  ) {
    return this.cash.adminCloseSession(
      req.user as { id: string; role: Role },
      id,
      dto,
    );
  }

  @Get('sessions/:id')
  sessionDetail(
    @Req() req: Request,
    @Param('id') id: string,
    @Query() query: Record<string, string>,
  ) {
    return this.cash.sessionDetail(
      req.user as { id: string; role: Role },
      id,
      query,
    );
  }

  private headerValue(req: Request, name: string) {
    const value = req.headers[name];
    const text = Array.isArray(value) ? value[0] : value;
    const trimmed = `${text ?? ''}`.trim();
    return trimmed.length > 0 ? trimmed : undefined;
  }
}
