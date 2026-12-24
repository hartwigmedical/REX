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
  // As samtools writes a tag, [NM]: alone, true when the read has it.
  const named = `[${tag}]`;
  // The tag and sign went by how a value is written alone, and so took 1 for a number's and a text's, which an
  // expression tells apart.
  const written = (sign: string, either: string) => {
    const text = `${named} ${sign} "${rule.value}"`;
    return rule.value.trim() && Number.isFinite(Number(rule.value)) ? `${named} ${sign} ${rule.value} ${either} ${text}` : text;
  };
  switch (rule.condition) {
    case 'present': return named;
    case 'absent': return '!' + named;
    case 'equals': return written('==', '||');
    case 'notEquals': return written('!=', '&&');
    case 'greaterThan': return `${named} > ${rule.value}`;
    case 'atLeast': return `${named} >= ${rule.value}`;
    case 'lessThan': return `${named} < ${rule.value}`;
    case 'atMost': return `${named} <= ${rule.value}`;
    case 'between': return `${named} >= ${rule.value} && ${named} <= ${rule.upperValue}`;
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
