// 追问时交给模型的训练库：球友问「怎么练」时从这里挑，不让模型自己编训练。
// 内容直接读 src/badminton/ 下的两个文件（报告用的也是它们），所以那两个文件改了网站也要重新发布
// （.github/workflows/deploy-cloud.yml 的 paths 里有它们）。
import drills from "../../src/badminton/coach_drills.json" with { type: "json" };
import texts from "../../src/badminton/coach_texts.json" with { type: "json" };

interface Drill {
  id: string; name: string; category: string; findings: string[]; formats: string[]; people: string; equipment: string;
  steps: string[]; volume: string; cues: string[]; standard: string;
}

function drillLine(d: Drill): string {
  const rules = texts.rules as unknown as Record<string, [string, ...unknown[]]>;
  const fixes = d.findings.map((f) => rules[f]?.[0]).filter(Boolean).join("、");
  const steps = d.steps.map((s) => s.replace(/。$/, "")).join("，");
  return `- 「${d.name}」（${d.category}；${d.formats.join("、")}；${d.people}；${d.equipment}）${fixes ? `针对：${fixes}。` : ""}做法：${steps}。量：${d.volume}。要点：${d.cues.join("；")}。达标：${d.standard}。`;
}

export const COACH_KNOWLEDGE = `【训练库】
球友问怎么练、练什么、怎么改时，从下面的训练里挑一到两条最对症的，说出训练的名字、怎么做、做多少和达标标准；不要自己编训练，训练库里没有对症的就直说没有。训练库里的数字（组数、个数、达标标准）是训练本身的，可以照用，不要把它们说成这场比赛的统计。单打、双打只挑标了对应形式的。

${texts.principles}

训练：
${(drills.drills as Drill[]).map(drillLine).join("\n")}`;
