/*
 * 商业化门禁（鸿蒙）：院校等级 + 账号权益。
 *
 * 规则完全以服务器为准，客户端不做硬编码：
 *   GET /api/v1/schools       -> 列出的学校 + 哪些已适配（official / ready）
 *   GET /api/v1/entitlement   -> 当前账号的 plan 与 features
 *
 * 现阶段服务器计费关闭，所有人都是 free（schedule + papers）；
 * 校内能力（导入 cookie / eLearning / 课表）只对「已适配学校」开放，其余按游客处理。
 */
import { Api } from './Api';
import { Db } from './Db';

export class SchoolInfo {
  id: string = '';
  name: string = '';
  official: boolean = false;
  ready: boolean = false;
}

export class Entitlement {
  plan: string = 'free';
  features: string[] = ['schedule', 'papers'];
  billingEnabled: boolean = false;

  has(feature: string): boolean {
    return this.features.indexOf(feature) >= 0;
  }
}

/** 拉取学校列表（公开接口；失败时退回「只支持复旦」的安全默认） */
export async function loadSchools(): Promise<SchoolInfo[]> {
  const out: SchoolInfo[] = [];
  try {
    const base = await Api.serverUrl();
    const res = await Api.getJson(`${base}/api/v1/schools`, false);
    const list = res['schools'] as Object[] | undefined;
    if (list !== undefined) {
      for (const raw of list) {
        const o = raw as Record<string, Object>;
        const info = new SchoolInfo();
        info.id = `${o['id'] ?? ''}`;
        info.name = `${o['name'] ?? info.id}`;
        info.official = o['official'] === true;
        info.ready = o['ready'] === true;
        out.push(info);
      }
    }
  } catch (e) {
    console.info(`[gate] schools failed: ${e}`);
  }
  if (out.length === 0) {
    const fallback = new SchoolInfo();
    fallback.id = 'fudan';
    fallback.name = '复旦大学';
    fallback.official = true;
    fallback.ready = true;
    out.push(fallback);
  }
  return out;
}

/** 当前账号的权益；没登录 / 接口失败时按「免费 + 仅日程论文」处理 */
export async function loadEntitlement(): Promise<Entitlement> {
  const token = await Api.token();
  const result = new Entitlement();
  if (token.length === 0) {
    return result;
  }
  try {
    const base = await Api.serverUrl();
    const res = await Api.getJson(`${base}/api/v1/entitlement`, true);
    result.plan = `${res['plan'] ?? 'free'}`;
    result.billingEnabled = res['billing_enabled'] === true;
    const features = res['features'] as Object[] | undefined;
    if (features !== undefined) {
      const list: string[] = [];
      for (const f of features) {
        list.push(`${f}`);
      }
      if (list.length > 0) {
        result.features = list;
      }
    }
  } catch (e) {
    console.info(`[gate] entitlement failed: ${e}`);
  }
  return result;
}

/** 用户选的学校（注册/设置里选过才生效） */
export async function currentSchool(): Promise<string> {
  return await Db.getSetting('school_id', '');
}

/** 校内能力（导入 cookie / eLearning / 课表）是否可用：学校已适配 + 账号有权重 */
export async function campusReady(): Promise<boolean> {
  const school = await currentSchool();
  if (school.length === 0) {
    return false;
  }
  const schools = await loadSchools();
  let official = false;
  for (const item of schools) {
    if (item.id === school && item.ready) {
      official = true;
    }
  }
  if (!official) {
    return false;
  }
  const ent = await loadEntitlement();
  return ent.has('campus');
}
