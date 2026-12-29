import { fileIo as fs, picker } from '@kit.CoreFileKit';
import common from '@ohos.app.ability.common';
import relationalStore from '@ohos.data.relationalStore';
import zlib from '@ohos.zlib';
import util from '@ohos.util';
import { Db } from './Db';

function writeText(path: string, text: string): void {
  const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
  try { fs.writeSync(file.fd, text); } finally { fs.closeSync(file); }
}

async function tableCounts(store: relationalStore.RdbStore): Promise<Record<string, number>> {
  const counts: Record<string, number> = {};
  const names = await store.querySql("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'");
  try {
    while (names.goToNextRow()) {
      const name = names.getString(0);
      const count = await store.querySql('SELECT COUNT(*) FROM "' + name.replace(/"/g, '""') + '"');
      try { if (count.goToFirstRow()) counts[name] = count.getLong(0); } finally { count.close(); }
    }
  } finally { names.close(); }
  return counts;
}

export async function exportDlpk(context: common.UIAbilityContext): Promise<string> {
  const options = new picker.DocumentSaveOptions();
  options.newFileNames = [`DanLume-${Db.today()}.dlpk`];
  const uris = await new picker.DocumentViewPicker(context).save(options);
  if (!uris.length) return '已取消导出';
  const id = 'danlume_export_' + Date.now() + '_' + Math.floor(Math.random() * 100000);
  const dir = context.cacheDir + '/' + id;
  const tempName = id + '.db';
  const dbPath = dir + '/lumina.db';
  const manifestPath = dir + '/manifest.json';
  const readmePath = dir + '/README.txt';
  const zipPath = dir + '/export.zip';
  let snapshot: relationalStore.RdbStore | null = null;
  fs.mkdirSync(dir);
  try {
    await Db.snapshot(tempName);
    snapshot = await relationalStore.getRdbStore(context, { name: tempName, securityLevel: relationalStore.SecurityLevel.S1 });
    const bytes = await context.resourceManager.getRawFileContent('backup-portable.sql');
    const script = util.TextDecoder.create('utf-8').decodeToString(bytes).trim();
    const stripped: string[] = [];
    const keys = await snapshot.querySql("SELECT key FROM settings WHERE key NOT IN ('school_id','ai_model','ai_tools_enabled','mail_watch_sender','mail_watch_enabled')");
    try { while (keys.goToNextRow()) stripped.push(keys.getString(0)); } finally { keys.close(); }
    for (const statement of script.split(/;\s*(?:\r?\n|$)/)) {
      if (statement.trim()) await snapshot.executeSql(statement);
    }
    const check = await snapshot.querySql('PRAGMA integrity_check');
    try {
      if (!check.goToFirstRow() || check.getString(0) !== 'ok') throw new Error('数据包完整性检查未通过');
    } finally { check.close(); }
    // VACUUM INTO 重建页，剥离的设置不会以空闲页或 WAL 字节残留在导出物中。
    await snapshot.executeSql('VACUUM INTO ?', [dbPath]);
    const counts = await tableCounts(snapshot);
    const manifest: Record<string, Object> = {
      'format': 'danlume-backup', 'format_version': 1, 'schema_version': 1, 'app': 'harmony',
      'app_version': '1.0.0', 'exported_at': new Date().toISOString(), 'tables': counts,
      'secrets_stripped': stripped.length > 0, 'stripped_keys': stripped
    };
    writeText(manifestPath, JSON.stringify(manifest));
    writeText(readmePath, 'DanLume 鸿蒙数据库备份。账号与邮箱凭据需要重新填写。下载的 PDF 等独立文件未打入包中。');
    await zlib.compressFiles([dbPath, manifestPath, readmePath], zipPath, {});
    const file: fs.File = await fs.open(uris[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try { await fs.copyFile(zipPath, file.fd); } finally { await fs.close(file); }
    return '已导出 .dlpk 数据包';
  } finally {
    try {
      if (snapshot) await snapshot.close();
    } finally {
      try { await relationalStore.deleteRdbStore(context, tempName); } finally { fs.rmdirSync(dir); }
    }
  }
}
