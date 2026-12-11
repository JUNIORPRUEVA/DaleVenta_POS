import { INestApplication, Injectable, ValidationPipe } from "@nestjs/common";
import { ConfigService } from "@nestjs/config";
import { PassportModule, PassportStrategy } from "@nestjs/passport";
import { Test } from "@nestjs/testing";
import { ExtractJwt, Strategy } from "passport-jwt";
import { randomBytes, randomUUID } from "node:crypto";
import jwt from "jsonwebtoken";
import request from "supertest";
import { RolesGuard } from "../auth/roles.guard";
import { PrismaService } from "../prisma/prisma.service";
import { AppReleasePublisherGuard } from "./app-release-publisher.guard";
import { AppUpdateReleasesController } from "./app-update-releases.controller";
import { AppUpdatesController } from "./app-updates.controller";
import { AppUpdatesService } from "./app-updates.service";

const secret = randomBytes(32).toString("hex");
const publisher = randomUUID();
@Injectable()
class LocalJwtStrategy extends PassportStrategy(Strategy) {
  constructor() { super({jwtFromRequest: ExtractJwt.fromAuthHeaderAsBearerToken(), secretOrKey: secret}); }
  validate(payload: {sub:string; role:string}) { return {id:payload.sub, role:payload.role}; }
}
const paths = [
  ["post", "", "createRelease", 201], ["get", "", "listReleases", 200],
  ["get", "/fixture", "getRelease", 200], ["patch", "/fixture", "updateRelease", 200],
  ["post", "/fixture/publish", "publishRelease", 201],
  ["post", "/fixture/revoke", "revokeRelease", 201],
  ["post", "/retention/windows-stable", "applyWindowsStableRetention", 201],
] as const;

describe("global release publisher HTTP authorization", () => {
  let app: INestApplication;
  let configured: unknown = publisher;
  const methods = Object.fromEntries(paths.map(([, , method]) => [method, jest.fn().mockResolvedValue({ok:true})]));
  const service = {...methods, check:jest.fn().mockResolvedValue({updateAvailable:false}),
    usesPrivateUpdateCheckCache: () => false};
  function call(method:string, path:string, token?:string) {
    let req = (request(app.getHttpServer()) as any)[method](`/api/app-updates/releases${path}`);
    if (token) req=req.set("Authorization", `Bearer ${token}`);
    if (method === "post" && path === "") return req.send({platform:"windows",channel:"stable",
      version:"1.0.99",buildNumber:999,fileName:"fixture.exe",fileSize:16,
      sha256:"b".repeat(64),downloadUrl:"https://downloads.example.test/fixture.exe"});
    if (method === "patch") return req.send({version:"1.0.99"});
    return req;
  }
  beforeAll(async () => {
    const module = await Test.createTestingModule({imports:[PassportModule],
      controllers:[AppUpdateReleasesController,AppUpdatesController],
      providers:[LocalJwtStrategy,RolesGuard,AppReleasePublisherGuard,
        {provide:ConfigService,useValue:{get:(key:string)=>key==="APP_RELEASE_PUBLISHER_USER_IDS"?configured:undefined}},
        {provide:PrismaService,useValue:{}}, {provide:AppUpdatesService,useValue:service}],
    }).compile();
    app=module.createNestApplication();
    app.useGlobalPipes(new ValidationPipe({whitelist:true,forbidNonWhitelisted:true,transform:true}));
    await app.init();
  });
  afterAll(async()=>app?.close());
  beforeEach(()=>{ configured=publisher; jest.clearAllMocks(); });

  it.each(paths)("requires JWT for %s %s", async (method,path) => {
    await call(method,path).expect(401);
    for(const mock of Object.values(methods)) expect(mock).not.toHaveBeenCalled();
  });
  it.each(paths)("denies another business administrator for %s %s", async (method,path) => {
    const token=jwt.sign({sub:randomUUID(),role:"ADMIN",companyId:randomUUID()},secret,{expiresIn:"1m"});
    const res=await call(method,path,token).set("x-publisher-user-id",publisher).expect(403);
    expect(res.body.code).toBe("APP_RELEASE_PUBLISHER_REQUIRED");
    for(const mock of Object.values(methods)) expect(mock).not.toHaveBeenCalled();
  });
  it.each(paths)("allows only the approved administrator for %s %s", async (method,path,serviceMethod,status) => {
    const token=jwt.sign({sub:publisher,role:"ADMIN"},secret,{expiresIn:"1m"});
    await call(method,path,token).expect(status);
    expect(methods[serviceMethod]).toHaveBeenCalledTimes(1);
  });
  it("fails closed when the list is absent or contains a wildcard",async()=>{
    const token=jwt.sign({sub:publisher,role:"ADMIN"},secret,{expiresIn:"1m"});
    for(const value of [undefined,"", "*", `${publisher},*`]) {
      configured=value;
      await call("post","/fixture/publish",token).expect(403);
    }
    expect(methods.publishRelease).not.toHaveBeenCalled();
  });
  it("does not promote a cashier even when the ID is on the publisher list",async()=>{
    const token=jwt.sign({sub:publisher,role:"CAJERO"},secret,{expiresIn:"1m"});
    await call("post","/fixture/publish",token).expect(403);
    expect(methods.publishRelease).not.toHaveBeenCalled();
  });
  it("leaves manifest and download public without granting release administration",async()=>{
    configured=undefined;
    await request(app.getHttpServer()).get("/api/app-updates/check")
      .query({platform:"windows",channel:"stable",version:"1.0.9",build:153}).expect(200);
    await request(app.getHttpServer()).get("/api/app-updates/windows/latest/download").expect(404);
    expect(service.check).toHaveBeenCalledTimes(2);
    for(const mock of Object.values(methods)) expect(mock).not.toHaveBeenCalled();
  });
});
