/*
 * 论文工具（本地）：查重近似 + AI 率启发式。
 *
 * 两件事都说清楚它们是「本地估算」，不是知网 / Turnitin，也不联网：
 *   * 查重：句子级完全相同 + 连续 12 字重合，给出相似度与重合片段数；
 *   * AI 率：看句长方差、连接词密度、排比结构这类「机器味」特征，给一个 0–100 的估计。
 * 真正接检测服务时，把这两个函数换成服务端调用即可，界面不用动。
 */

/** 文本 → 句子列表（中英文句末标点都算） */
function sentencesOf(text: string): string[] {
  const out: string[] = [];
  let buf = '';
  for (let i = 0; i < text.length; i += 1) {
    const ch = text.charAt(i);
    buf += ch;
    if (ch === '。' || ch === '！' || ch === '？' || ch === '.' || ch === '!' || ch === '?'
      || ch === '\n') {
      const s = buf.trim();
      if (s.length >= 6) {
        out.push(s);
      }
      buf = '';
    }
  }
  const tail = buf.trim();
  if (tail.length >= 6) {
    out.push(tail);
  }
  return out;
}

function shingles(text: string, size: number): string[] {
  const out: string[] = [];
  const clean = text.replace(/\s+/g, '');
  for (let i = 0; i + size <= clean.length; i += 1) {
    out.push(clean.substring(i, i + size));
  }
  return out;
}

function ratio(a: number, b: number): number {
  return b === 0 ? 0 : a / b;
}

/** 查重报告 */
export function duplicateReport(text: string): string {
  const sentences = sentencesOf(text);
  if (sentences.length === 0) {
    return '没有识别出完整句子，换一段正文再试。';
  }
  // 1) 完全相同的句子
  const seen: Record<string, number> = {};
  let repeatedSentences = 0;
  for (const s of sentences) {
    const key = s.replace(/\s+/g, '');
    const count = seen[key] === undefined ? 0 : seen[key];
    if (count > 0) {
      repeatedSentences += 1;
    }
    seen[key] = count + 1;
  }
  // 2) 连续 12 字重合：句子之间两两比，统计「被重复覆盖的字数」
  const size = 12;
  const owners: Record<string, number> = {};
  const overlapChars: boolean[] = [];
  const global = text.replace(/\s+/g, '');
  for (let i = 0; i + size <= global.length; i += 1) {
    overlapChars.push(false);
  }
  for (const s of sentences) {
    for (const gram of shingles(s, size)) {
      const owner = owners[gram];
      if (owner !== undefined && owner !== s.length) {
        owners[gram] = s.length;
        // 标记这段字被重合
        const idx = global.indexOf(gram);
        if (idx >= 0) {
          for (let k = idx; k < idx + size; k += 1) {
            overlapChars[k] = true;
          }
        }
      } else if (owner === undefined) {
        owners[gram] = s.length;
      }
    }
  }
  let overlap = 0;
  for (const flag of overlapChars) {
    if (flag) {
      overlap += 1;
    }
  }
  const duplicateRate = Math.round(ratio(repeatedSentences, sentences.length) * 100);
  const overlapRate = Math.round(ratio(overlap, global.length) * 100);
  const lines: string[] = [];
  lines.push(`句子数：${sentences.length}`);
  lines.push(`完全重复的句子：${repeatedSentences} 句（${duplicateRate}%）`);
  lines.push(`连续 ${size} 字重合占比：${overlapRate}%`);
  lines.push('');
  lines.push('综合评价：' + (overlapRate < 5
    ? '基本没有重复，可以放心。'
    : (overlapRate < 15 ? '有少量重复，看看重复的段落能不能改写。' : '重复较多，建议逐段改写并补引用。')));
  lines.push('');
  lines.push('说明：这是本地近似检测，只比对「这篇文章自己」的句子与片段，不联网、不比对数据库；正式查重请用学校指定的系统。');
  return lines.join('\n');
}

/** AI 率启发式 */
export function aiRateReport(text: string): string {
  const sentences = sentencesOf(text);
  if (sentences.length < 3) {
    return '句子太少（<3），至少粘贴一段完整正文。';
  }
  let total = 0;
  const lengths: number[] = [];
  for (const s of sentences) {
    const len = s.replace(/\s+/g, '').length;
    lengths.push(len);
    total += len;
  }
  const avg = total / sentences.length;
  let variance = 0;
  for (const len of lengths) {
    variance += (len - avg) * (len - avg);
  }
  const sd = Math.sqrt(variance / sentences.length);
  // 人写的句子长短差得多；AI 写的更整齐（标准差小）
  let score = 0;
  if (sd < avg * 0.25) {
    score += 35;
  } else if (sd < avg * 0.4) {
    score += 20;
  }
  const connectors = ['因此', '此外', '然而', '总之', '综上所述', '首先', '其次', '最后', '值得注意'];
  let connectorHits = 0;
  for (const c of connectors) {
    let idx = text.indexOf(c);
    while (idx >= 0) {
      connectorHits += 1;
      idx = text.indexOf(c, idx + c.length);
    }
  }
  if (connectorHits >= sentences.length * 0.3) {
    score += 25;
  } else if (connectorHits >= sentences.length * 0.15) {
    score += 12;
  }
  const colonList = (text.match(/：/g) || []).length;
  if (colonList >= 3) {
    score += 15;
  }
  const emDash = (text.match(/——/g) || []).length;
  if (emDash >= 2) {
    score += 10;
  }
  const bulletLike = (text.match(/(\d+[\.、]|·|- )/g) || []).length;
  if (bulletLike >= 4) {
    score += 15;
  }
  if (score > 95) {
    score = 95;
  }
  const lines: string[] = [];
  lines.push(`估算 AI 率：${score}%`);
  lines.push(`平均句长 ${Math.round(avg)} 字，句长标准差 ${Math.round(sd)}`);
  lines.push(`连接词命中 ${connectorHits} 次，列表/条目 ${bulletLike} 处`);
  lines.push('');
  lines.push(score < 30
    ? '读起来偏「人写」：句子长短不一，口语与书面混着来。'
    : (score < 60 ? '介于两者之间：结构有些整齐，可以打散几处排比。' : '读起来偏「机器味」：建议把长句拆开、加些具体细节和个人语气。'));
  lines.push('');
  lines.push('说明：这是根据句长分布、连接词密度、列表结构算的本地启发式，跟知网 / Turnitin 的 AI 检测不是一回事，只作写作自查参考。');
  return lines.join('\n');
}
