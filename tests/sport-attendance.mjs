import { spawnSync } from 'node:child_process';
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

// 在真实浏览器 DOM 中跑离线考勤样例；不访问官网，也不使用个人成绩。
const script = readFileSync(new URL('../entry/src/main/resources/rawfile/sport-attendance.js', import.meta.url), 'utf8');
const cases = [
  ['public student entry', '<select id="dlljs"><option selected value="st">学生</option></select><input id="Button1" type="submit" value="登录系统"><a href="#">课外活动考勤</a><p>每周三14:00</p>', 'login'],
  ['other form', '<input type="password"><h2>课外活动考勤</h2><span>本人出勤次数：12次</span>', 'waiting'],
  ['other page', '<h2>通知公告</h2><span>本人出勤次数：12次</span>', 'waiting'],
  ['valid zero', '<h2>课外活动考勤</h2><span>本人出勤次数：0次</span>', 'count:0'],
  ['label pair', '<h2>课外活动考勤统计</h2><p>学号</p><table><tr><td>有效出勤次数</td><td>12次</td></tr></table>', 'count:12'],
  ['summary grid', '<h2>课外活动考勤</h2><table><tr><th>学号</th><th>出勤次数</th></tr><tr><td>100000</td><td>8</td></tr></table>', 'count:8'],
  ['multiple semesters', '<h2>课外活动考勤</h2><table><tr><th>学号</th><th>出勤次数</th></tr><tr><td>100000</td><td>8</td></tr><tr><td>100000</td><td>10</td></tr></table>', 'unconfirmed'],
  ['unrelated number', '<h2>课外活动考勤</h2><p>学号</p><p>考勤要求：30次</p><p>出勤次数查询时间14:00</p>', 'unconfirmed'],
  ['conflicting counts', '<h2>课外活动考勤</h2><span>本人出勤次数：10次</span><span>本人出勤次数：12次</span>', 'unconfirmed'],
  ['UIS is not a result page', '<h2>课外活动考勤</h2><span>本人出勤次数：8次</span>', 'waiting', 'https://id.fudan.edu.cn/uc/'],
  ['retired service is not a result page', '<h2>课外活动考勤</h2><span>本人出勤次数：8次</span>', 'waiting', 'https://tac.fudan.edu.cn/thirds/tjb.act']
];
const html = `<!doctype html><meta charset="utf-8"><pre id="report"></pre><script>
function probe(document) { return ${script} }
const outcomes = [];
for (const [name, markup, expected, address] of ${JSON.stringify(cases)}) {
  const dom = new DOMParser().parseFromString(markup, 'text/html');
  const login = dom.getElementById('Button1');
  let submitted = false;
  if (login) login.onclick = () => { submitted = true; };
  const doc = new Proxy(dom, {get(obj, key) {
    if (key === 'location') return new URL(address || 'https://fdtyjw.fudan.edu.cn/sportscore/');
    const value = obj[key]; return typeof value === 'function' ? value.bind(obj) : value;
  }});
  const got = probe(doc);
  outcomes.push(got === expected && !submitted ? 'PASS '+name : 'FAIL '+name+' expected '+expected+' got '+got+' old login clicked '+submitted);
}
document.getElementById('report').textContent = outcomes.join('\\n');
</script>`;
const dir = mkdtempSync(join(tmpdir(), 'danlume-sport-test-'));
const file = join(dir, 'fixtures.html');
writeFileSync(file, html);
const browser = process.env.CHROME_BIN || 'C:/Program Files/Google/Chrome/Application/chrome.exe';
const test = spawnSync(browser, ['--headless', '--disable-gpu', '--disable-background-networking',
  '--user-data-dir=' + join(dir, 'profile'), '--dump-dom', pathToFileURL(file).href], { encoding: 'utf8', timeout: 40000 });
const report = test.stdout?.match(/<pre id="report">([^<]+)<\/pre>/)?.[1];
if (!report || test.status !== 0) throw new Error('浏览器未返回测试结果：' + (test.error?.message || test.stderr?.slice(-500)));
console.log(report);
if (report.includes('FAIL') || report.split('\n').length !== cases.length) process.exitCode = 1;
