(function () {
  const trusted = (doc) => doc.location.origin === 'https://fdtyjw.fudan.edu.cn'
    && /^\/sportscore(?:\/|$)/i.test(doc.location.pathname);
  if (!trusted(document)) return 'waiting';
  const tidy = (value) => String(value || '').replace(/\s+/g, '').replace(/[：:]$/, '');
  const text = (node) => tidy(node.textContent);
  const countLabel = /^(?:(?:本人|本学期|课外活动|实际|累计|总|有效)*(?:出勤|考勤|刷锻)次数|有效次数|总次数)$/;
  const valueOf = (value) => /^(?:0|[1-9]\d{0,4})次?$/.test(value) ? Number(value.replace(/次$/, '')) : null;
  const heading = /^(?:我的|个人|学生|本学期)?课外活动(?:出勤|考勤)(?:记录|明细|情况|查询|统计|信息|表)?$/;
  const resultValues = new Set();
  let attendancePage = false;
  let menu = null;
  let login = false;
  const seen = new Set();

  function visit(doc) {
    if (!doc || seen.has(doc) || !trusted(doc)) return;
    seen.add(doc);
    for (const frame of doc.querySelectorAll('iframe, frame')) {
      try { visit(frame.contentDocument); } catch (_) { /* 跨域认证页面由官网处理 */ }
    }
    const entry = doc.querySelector('select#dlljs');
    if (entry && doc.querySelector('#Button1')) {
      login = true;
      return;
    }
    if (doc.querySelector('input[type=password]')) return;
    const elements = Array.from(doc.querySelectorAll('h1,h2,h3,caption,legend,th,td,label,strong,span,div,p'));
    const labels = elements.filter((e) => e.childElementCount === 0 && !e.closest('a, nav, form input, script, style'));
    const logout = Array.from(doc.querySelectorAll('a,button')).some((e) => /^(?:安全退出|退出系统|退出登录|注销登录|注销)$/.test(text(e)));
    const personal = logout || labels.some((e) => /^(?:学号|姓名|学生学号|学生姓名)$/.test(text(e)));
    const isResult = heading.test(tidy(doc.title)) || labels.some((e) => heading.test(text(e)));
    if (personal && !menu) {
      menu = Array.from(doc.querySelectorAll('a')).find((a) => text(a) === '课外活动考勤'
        && (a.getAttribute('href') !== '#' || a.hasAttribute('onclick')));
    }
    if (!isResult) return;
    attendancePage = true;
    // 游客首页/公告没有本人考勤上下文。带「本人」的明确统计字段也可作为个人结果标记。
    if (!personal && !labels.some((e) => /^本人(?:出勤|考勤|刷锻)次数/.test(text(e)))) return;
    function add(value) {
      const n = valueOf(value);
      if (n !== null) resultValues.add(n);
    }
    for (const label of labels) {
      const t = text(label);
      const inline = /^(.+?次数)[：:]((?:0|[1-9]\d{0,4})次?)$/.exec(t);
      if (inline && countLabel.test(inline[1])) add(inline[2]);
      if (countLabel.test(t)) {
        const next = label.nextElementSibling;
        if (next && next.childElementCount === 0) add(text(next));
      }
    }
    for (const table of doc.querySelectorAll('table')) {
      const rows = Array.from(table.rows);
      for (let i = 0; i < rows.length; i++) {
        const cells = Array.from(rows[i].cells);
        if (cells.some(c => c.querySelector('table'))) continue;
        for (let j = 0; j < cells.length; j++) {
          if (!countLabel.test(text(cells[j]))) continue;
          if (j + 1 < cells.length) add(text(cells[j + 1]));
          // 单行统计表；逐条明细或多个学期不能拿首行数字当总数。
          if (i + 2 === rows.length && rows[i + 1].cells.length === cells.length) {
            add(text(rows[i + 1].cells[j]));
          }
        }
      }
    }
  }
  visit(document);
  if (resultValues.size === 1) return 'count:' + Array.from(resultValues)[0];
  if (attendancePage) return 'unconfirmed';
  if (login) return 'login';
  if (menu && !menu.dataset.danlumeOpened) {
    menu.dataset.danlumeOpened = '1';
    menu.click();
    return 'opening';
  }
  return 'waiting';
})()
