/**
 * A colour rule as the engine's ReadRules.TagRule codes it: its when and colour expressions, or, for one saved before
 * rules were expressions alone, a tag and a sign, which still pick its reads until its expression is typed.
 */
export interface TagRule { id?: string; tag: string; condition: string; value: string; upperValue: string; red: number; green: number; blue: number; enabled: boolean; whenExpression?: string; colourExpression?: string }

/**
 * A rule saved with a tag and a sign, as the expression that picks the same reads, as the engine's tagExpression: what
 * its box shows, which typing over makes the rule's own. Nothing for a rule with no tag, which picks nothing.
 */
export function tagExpression(rule: TagRule): string {
  const tag = rule.tag?.trim(); if (!tag) return '';
  const has = /^[A-Z][A-Z0-9]$/.test(tag) ? tag : `has(${tag})`, literal = (text: string) => text.trim() && Number.isFinite(Number(text)) ? text : `"${text}"`;
  switch (rule.condition) {
    case 'present': return has;
    case 'absent': return '!' + has;
    case 'equals': return `${tag} == ${literal(rule.value)}`;
    case 'notEquals': return `${has} && ${tag} != ${literal(rule.value)}`;
    case 'greaterThan': return `${tag} > ${rule.value}`;
    case 'atLeast': return `${tag} >= ${rule.value}`;
    case 'lessThan': return `${tag} < ${rule.value}`;
    case 'atMost': return `${tag} <= ${rule.value}`;
    case 'between': return `${tag} >= ${rule.value} && ${tag} <= ${rule.upperValue}`;
    default: return '';
  }
}

/** What a rule picks, as its box shows it: its expression, or the one its tag and sign stand for. */
export const whenOf = (rule: TagRule) => rule.whenExpression?.trim() ? rule.whenExpression : tagExpression(rule);

/** A rule in one line, as the engine's summary, for the card's copy: what it picks, and its colour after a bar. */
export function ruleSummary(rule: TagRule) {
  const tint = rule.colourExpression?.trim() ?? '';
  return rule.whenExpression?.trim() ? rule.whenExpression.trim() + (tint ? ` | ${tint}` : '') : tagExpression(rule);
}

/** What a colour rule takes, behind the card's (i), as the desktop says it. */
export const rulesHelp = `Colours the reads a rule picks. The first rule to pick a read wins.

mapq < 30
NM >= 3 && !duplicate
NM: reads with the tag
!NM: reads without it

Colour: blank uses the swatch, or orange, #ff8000

Fields: mapq, length, clip, insert, mismatches, reverse, duplicate, secondary, supplementary`;
