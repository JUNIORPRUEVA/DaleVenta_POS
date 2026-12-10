import { randomBytes, randomInt, randomUUID } from 'node:crypto';
import http from 'node:http';
import jwt from 'jsonwebtoken';
import { io, Socket } from 'socket.io-client';
import { PrismaClient } from '@prisma/client';
import { AppUpdatesService } from './app-updates.service';
import { CatalogRealtimeRelayService } from '../products/catalog-realtime-relay.service';
import { GuardianAlertService } from '../guardian/guardian.alert.service';

const url = process.env.GUARDIAN_UAT_DATABASE_URL ?? '';
const suite = url ? describe : describe.skip;

suite('owned local updater PostgreSQL and authenticated Socket.IO', () => {
  let db: PrismaClient;
  let companies: {id:string}[] = [];
  let releaseId: string | undefined;
  const previous = { ...process.env };
  beforeAll(async () => {
    const target = new URL(url);
    if (target.hostname !== '127.0.0.1' || target.port !== '55500' ||
        target.pathname !== '/fullpos_ecf_ephemeral_test') throw new Error('Owned local DB required');
    process.env.GUARDIAN_ENABLED = 'true';
    process.env.GUARDIAN_ALERTS_ENABLED = 'true';
    process.env.GUARDIAN_ALERT_RECIPIENT = '18095550000';
    process.env.NOTIFICATIONS_ENABLED = '0';
    db = new PrismaClient({datasources:{db:{url}},log:[]});
    for (let i=0;i<2;i++) companies.push(await db.company.create({
      data:{name:'Updater local fixture',slug:`updater-${randomUUID()}`,guardianEnabled:true},select:{id:true}}));
  });
  afterAll(async () => {
    if (releaseId) await db.appRelease.deleteMany({where:{id:releaseId}});
    if (companies.length) await db.company.deleteMany({where:{id:{in:companies.map(c=>c.id)}}});
    await db?.$disconnect();
    for(const name of ['GUARDIAN_ENABLED','GUARDIAN_ALERTS_ENABLED','GUARDIAN_ALERT_RECIPIENT','NOTIFICATIONS_ENABLED']) {
      if(previous[name]===undefined) delete process.env[name];else process.env[name]=previous[name];
    }
  });

  it('concurrent repeated incidents retain all evidence and enqueue one alert per tenant/device/cause/window', async () => {
    const alerts = new GuardianAlertService(db as any,{enqueueWhatsAppRawText:jest.fn()} as any);
    const rows:string[]=[];
    async function incident(change:Record<string,unknown>={}) {
      const row=await db.guardianIncident.create({data:{companyId:companies[0].id,
        eventId:randomUUID(),fingerprint:'updater-local-fixture',module:'updater',operation:'actualizacion:CHECK_ERROR',
        deviceId:'device-a',severity:'SEV3',occurredAt:new Date('2026-12-10T12:01:00Z'),
        payload:{message:'Failed host lookup OS 11001'},...change} as any,select:{id:true}});
      rows.push(row.id);return row.id;
    }
    const repeat = await Promise.all(Array.from({length:8},()=>incident()));
    const plans = await Promise.all(repeat.map(id=>alerts.planForIncident(id)));
    expect(plans.filter(p=>p.created)).toHaveLength(1);
    expect(plans.filter(p=>p.skipped==='UPDATER_REPEAT_GROUPED')).toHaveLength(7);
    for (const change of [{companyId:companies[1].id},{deviceId:'device-b'},
      {payload:{message:'connection timeout'}},{occurredAt:new Date('2026-12-10T18:01:00Z')},
      {module:'cash'},{severity:'SEV1'}, {payload:{message:'signature hash mismatch'}}]) {
      expect((await alerts.planForIncident(await incident(change))).created).toBe(true);
    }
    expect(await db.guardianIncident.count({where:{companyId:{in:companies.map(c=>c.id)},id:{in:rows}}})).toBe(15);
    expect(await db.guardianAlert.count({where:{incident:{companyId:{in:companies.map(c=>c.id)}},incidentId:{in:rows}}})).toBe(8);
    expect((await alerts.planForIncident(repeat[1])).created).toBe(false);
    expect(await db.guardianEvidence.count({where:{incidentId:{in:repeat},kind:'updater_alert_grouped'}})).toBe(7);
    const urgent = await incident({module:'cash',severity:'SEV1'});
    await alerts.planMissingAlerts(1);
    expect(await db.guardianAlert.count({where:{incidentId:urgent}})).toBe(1);
  });

  it('a committed publication reaches two authenticated company sockets with public metadata only', async () => {
    const secret=randomBytes(32).toString('hex');
    const config={get:(name:string)=>name==='JWT_SECRET'?secret:undefined} as any;
    const relay=new CatalogRealtimeRelayService(config);
    const server=http.createServer();relay.attach(server);
    await new Promise<void>(resolve=>server.listen(0,'127.0.0.1',resolve));
    const port=(server.address() as any).port;
    const clients:Socket[]=[];
    try {
      const unauthenticated=io(`http://127.0.0.1:${port}`,{transports:['websocket'],reconnection:false,
        auth:{token:randomBytes(16).toString('hex')}});
      clients.push(unauthenticated);
      await new Promise<void>((resolve,reject)=>{
        unauthenticated.once('connect',()=>reject(new Error('Unauthenticated socket accepted')));
        unauthenticated.once('connect_error',()=>resolve());
      });
      unauthenticated.disconnect();
      clients.pop();
      for(const company of companies) {
        const client=io(`http://127.0.0.1:${port}`,{transports:['websocket'],reconnection:false,
          auth:{token:jwt.sign({sub:randomUUID(),companyId:company.id,role:'ADMIN'},secret,{expiresIn:'1m'})}});
        clients.push(client);
        await new Promise<void>((resolve,reject)=>{client.once('connect',resolve);client.once('connect_error',reject)});
      }
      const messages=clients.map(client=>new Promise<unknown>((resolve,reject)=>{
        const timer=setTimeout(()=>reject(new Error('Publication signal missing')),5000);
        client.once('app-release.published',data=>{clearTimeout(timer);resolve(data)});
      }));
      const service=new AppUpdatesService(db as any,config,{deleteObject:jest.fn()} as any,relay);
      const build=randomInt(1600000000,1700000000);
      const release=await service.createRelease({platform:'windows',channel:'stable',version:'1.0.99',buildNumber:build,
        fileName:'fixture.exe',fileSize:16,sha256:'b'.repeat(64),downloadUrl:'https://downloads.example.test/fixture.exe',signed:true});
      releaseId=release.id;
      await service.publishRelease(releaseId,{retentionDryRun:true});
      for(const message of await Promise.all(messages)) expect(message).toEqual({
        eventId:`app-release:${releaseId}`,platform:'windows',channel:'stable',buildNumber:build});
      expect((await db.appRelease.findUniqueOrThrow({where:{id:releaseId}})).status).toBe('PUBLISHED');
    } finally {
      for(const client of clients) client.disconnect();
      relay.onModuleDestroy();
      if(server.listening) await new Promise<void>(resolve=>server.close(()=>resolve()));
    }
  },15000);
});
