/*
 * 班级共用日程（鸿蒙）：和服务端 /api/v1/classes/... 对接。
 *
 * 规则（用户 2026-11-27 确认）：
 *   * 只同步「班级日历」——辅导员/班干部建的班会、通知、集体活动；
 *   * 同学各自的私人日程不上传、管理员也看不到；
 *   * 第一个加入班级的账号是 admin，其余是 member；member 只读。
 */
import { Db, ClassEventRow, ClassInfo } from './Db';
import { Api } from './Api';

export class ClassResult {
  ok: boolean = false;
  message: string = '';
  role: string = '';
}

function eventFrom(o: Record<string, Object>, classId: string): ClassEventRow {
  const row: ClassEventRow = {
    uid: `${o['uid'] ?? ''}`,
    classId: classId,
    title: `${o['title'] ?? ''}`,
    description: `${o['description'] ?? ''}`,
    date: `${o['date'] ?? ''}`,
    startTime: `${o['start_time'] ?? ''}`,
    endTime: `${o['end_time'] ?? ''}`,
    updatedAt: `${o['updated_at'] ?? ''}`,
    deleted: o['deleted'] === true,
  };
  return row;
}

async function authPost(path: string, body: Record<string, Object>): Promise<Record<string, Object>> {
  const token = await Api.token();
  if (token.length === 0) {
    throw new Error('先登录账号');
  }
  const base = await Api.serverUrl();
  return await Api.postJson(`${base}${path}`, JSON.stringify(body), token);
}

/** 加入（第一个加入的人自动是管理员） */
export async function joinClass(classId: string): Promise<ClassResult> {
  const out = new ClassResult();
  const id = classId.trim();
  if (id.length === 0) {
    out.message = '班级号不能为空（例如 fudan-2026-cs2）';
    return out;
  }
  try {
    const data = await authPost('/api/v1/classes/join', { 'class_id': id });
    out.ok = true;
    out.role = `${data['role'] ?? 'member'}`;
    await Db.setSetting('class_id', id);
    out.message = out.role === 'admin'
      ? `已创建并加入 ${id}（你是管理员）`
      : `已加入 ${id}`;
  } catch (e) {
    out.message = `加入失败：${e instanceof Error ? e.message : e}`;
  }
  return out;
}

export async function leaveClass(classId: string): Promise<string> {
  const token = await Api.token();
  const base = await Api.serverUrl();
  const data = await Api.deleteJson(`${base}/api/v1/classes/${encodeURIComponent(classId)}`, token);
  await Db.classEventsReplace(classId, []);
  await Db.setSetting('class_id', '');
  return `${data['ok'] === true ? '已退出' : '退出失败'} ${classId}`;
}

export async function myClasses(): Promise<ClassInfo[]> {
  const token = await Api.token();
  if (token.length === 0) {
    return [];
  }
  const base = await Api.serverUrl();
  const data = await Api.getJson(`${base}/api/v1/classes`, true);
  const items = data['items'] as Object[] | undefined;
  const out: ClassInfo[] = [];
  if (items !== undefined) {
    for (const raw of items) {
      const o = raw as Record<string, Object>;
      out.push({ classId: `${o['class_id'] ?? ''}`, role: `${o['role'] ?? 'member'}` });
    }
  }
  return out;
}

/** 拉取班级日程并覆盖本地缓存；返回角色 */
export async function syncClassEvents(classId: string): Promise<string> {
  const token = await Api.token();
  const base = await Api.serverUrl();
  const data = await Api.getJson(`${base}/api/v1/classes/${encodeURIComponent(classId)}/events`, true);
  const items = data['items'] as Object[] | undefined;
  const rows: ClassEventRow[] = [];
  if (items !== undefined) {
    for (const raw of items) {
      rows.push(eventFrom(raw as Record<string, Object>, classId));
    }
  }
  await Db.classEventsReplace(classId, rows);
  return `${data['role'] ?? 'member'}`;
}

/** 管理员新增 / 修改 / 删除一条班级日程（deleted=true 为墓碑） */
export async function saveClassEvent(classId: string, row: ClassEventRow): Promise<string> {
  const body: Record<string, Object> = {
    'uid': row.uid,
    'title': row.title,
    'description': row.description,
    'date': row.date,
    'start_time': row.startTime,
    'end_time': row.endTime,
    'deleted': row.deleted,
  };
  try {
    await authPost(`/api/v1/classes/${encodeURIComponent(classId)}/events`, body);
    await syncClassEvents(classId);
    return row.deleted ? '已删除班级日程' : '已保存到班级日程';
  } catch (e) {
    return `保存失败：${e instanceof Error ? e.message : e}`;
  }
}
