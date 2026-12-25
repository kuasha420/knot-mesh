import type { SwarmModel } from '../types/knot';

export const DEFAULT_MODEL_ID = 'gemini-4-neon-high';

export interface GroupedModelOption extends SwarmModel {
  shortLabel: string;
  depthLabel: string;
}

export interface ModelFamilyGroup {
  groupName: string;
  family: string;
  models: GroupedModelOption[];
}

interface KnownFamilyMatcher {
  family: string;
  groupName: string;
  prefixLabel: string;
  matches: (id: string) => boolean;
}

const KNOWN_FAMILIES: KnownFamilyMatcher[] = [
  {
    family: 'gemini-4-neon',
    groupName: '⚡ Gemini 4 Neon',
    prefixLabel: '4 Neon',
    matches: (id) => id.startsWith('gemini-4-neon'),
  },
  {
    family: 'gemini-helium',
    groupName: '🧠 Gemini Helium',
    prefixLabel: 'Helium',
    matches: (id) => id.startsWith('gemini-helium'),
  },
  {
    family: 'gemini-4-carbon',
    groupName: '🧠 Gemini 4 Carbon',
    prefixLabel: '4 Carbon',
    matches: (id) => id.startsWith('gemini-4-carbon'),
  },
  {
    family: 'gemini-4-hydrogen',
    groupName: '⚡ Gemini 4 Hydrogen',
    prefixLabel: '4 Hydrogen',
    matches: (id) => id.startsWith('gemini-4-hydrogen'),
  },
  {
    family: 'claude',
    groupName: '🎭 Anthropic Claude',
    prefixLabel: 'Claude',
    matches: (id) => id.includes('claude'),
  },
  {
    family: 'oss',
    groupName: '🌐 Open Source / Local',
    prefixLabel: 'OSS',
    matches: (id) => id.includes('gpt-oss'),
  },
];

function inferDepthLabel(modelId: string): string {
  if (modelId.includes('-high')) return 'High Thinking';
  if (modelId.includes('-medium')) return 'Medium Thinking';
  if (modelId.includes('-low')) return 'Low Thinking';
  if (modelId.includes('-thinking')) return 'Extended Thinking';
  return 'Standard';
}

function titleCaseSegment(segment: string): string {
  return segment.length > 0 ? segment[0].toUpperCase() + segment.slice(1) : segment;
}

function inferDynamicFamily(model: SwarmModel): { family: string; groupName: string } {
  const lower = model.id.toLowerCase();
  const stripped = lower.replace(/-(high|medium|low|thinking)$/, '');
  if (stripped.startsWith('gemini-')) {
    const parts = stripped.split('-');
    const label = parts.map(titleCaseSegment).join(' ');
    return { family: stripped, groupName: `✨ ${label}` };
  }
  if (model.provider && model.provider !== 'google') {
    const providerLabel = titleCaseSegment(model.provider);
    return { family: model.provider.toLowerCase(), groupName: `✨ ${providerLabel}` };
  }
  return { family: 'custom', groupName: '✨ Custom / Other Models' };
}

function formatKnownShortLabel(model: SwarmModel, matcher: KnownFamilyMatcher, depthLabel: string): string {
  if (matcher.family === 'claude') {
    if (model.id.includes('opus')) return 'Claude Opus • Thinking';
    if (model.id.includes('sonnet')) return 'Claude Sonnet • Thinking';
    return model.name || `${matcher.prefixLabel} • ${depthLabel}`;
  }
  if (matcher.family === 'oss') {
    return model.name || `${matcher.prefixLabel} • ${depthLabel}`;
  }
  return `${matcher.prefixLabel} • ${depthLabel}`;
}

/**
 * Groups models by their model family and thinking depth, prioritizing frontier
 * Gemini 4 families while gracefully grouping any dynamic or unknown models.
 */
export function groupModelsByDepth(models: SwarmModel[]): ModelFamilyGroup[] {
  if (!models || models.length === 0) {
    return [];
  }

  const groupMap = new Map<string, ModelFamilyGroup>();
  for (const spec of KNOWN_FAMILIES) {
    groupMap.set(spec.family, {
      groupName: spec.groupName,
      family: spec.family,
      models: [],
    });
  }

  const dynamicOrder: string[] = [];

  for (const model of models) {
    const lowerId = model.id.toLowerCase();
    const depthLabel = inferDepthLabel(lowerId);
    const known = KNOWN_FAMILIES.find((spec) => spec.matches(lowerId));

    if (known) {
      const target = groupMap.get(known.family);
      if (target) {
        target.models.push({
          ...model,
          shortLabel: formatKnownShortLabel(model, known, depthLabel),
          depthLabel: known.family === 'claude' ? 'Thinking' : depthLabel,
        });
      }
      continue;
    }

    const { family, groupName } = inferDynamicFamily(model);
    let target = groupMap.get(family);
    if (!target) {
      target = { groupName, family, models: [] };
      groupMap.set(family, target);
      dynamicOrder.push(family);
    }

    const shortLabel = model.name || `${model.id} • ${depthLabel}`;
    target.models.push({ ...model, shortLabel, depthLabel });
  }

  const orderedFamilies = [
    ...KNOWN_FAMILIES.map((spec) => spec.family),
    ...dynamicOrder.filter((f) => f !== 'custom'),
    ...(groupMap.has('custom') ? ['custom'] : []),
  ];

  const result: ModelFamilyGroup[] = [];
  for (const family of orderedFamilies) {
    const group = groupMap.get(family);
    if (group && group.models.length > 0) {
      result.push(group);
    }
  }

  return result;
}
