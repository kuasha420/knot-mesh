import React from 'react';
import { Cpu, Laptop, Monitor, Terminal } from 'lucide-react';

export interface ModelBadge {
  label: string;
  bg: string;
}

export function formatTokenExpiry(expiryIso?: string): string {
  if (!expiryIso) return '-';
  try {
    const clean = expiryIso.replace(/(\.\d{6})\d+/, '$1').replace('Z', '+00:00');
    const exp = new Date(clean).getTime();
    if (Number.isNaN(exp)) {
      return expiryIso.slice(11, 19) || '-';
    }
    const diffSec = Math.floor((exp - Date.now()) / 1000);
    if (diffSec <= 0) return 'Expired';
    const mins = Math.floor(diffSec / 60);
    if (mins < 60) return `in ${mins}m`;
    const hrs = Math.floor(mins / 60);
    const remMins = mins % 60;
    return `in ${hrs}h ${remMins}m`;
  } catch (err) {
    console.warn('Failed to parse reset time date:', err);
    return expiryIso.slice(11, 19) || '-';
  }
}

export function getModelBadge(modelId: string): ModelBadge {
  const lower = modelId.toLowerCase();
  if (lower.includes('neon')) {
    return { label: 'NEON', bg: 'bg-night-cyan/15 text-night-cyan border-night-cyan/30' };
  }
  if (lower.includes('helium')) {
    return { label: 'HELIUM', bg: 'bg-indigo-500/15 text-indigo-300 border-indigo-500/30' };
  }
  if (lower.includes('carbon')) {
    return { label: 'CARBON', bg: 'bg-purple-500/15 text-purple-300 border-purple-500/30' };
  }
  if (lower.includes('hydrogen')) {
    return { label: 'HYDROGEN', bg: 'bg-sky-500/15 text-sky-300 border-sky-500/30' };
  }
  if (lower.includes('pro')) {
    return { label: 'PRO', bg: 'bg-purple-500/15 text-purple-300 border-purple-500/30' };
  }
  if (lower.includes('claude')) {
    return { label: 'CLAUDE', bg: 'bg-amber-500/15 text-amber-300 border-amber-500/30' };
  }
  if (lower.includes('oss')) {
    return { label: 'OSS', bg: 'bg-emerald-500/15 text-emerald-300 border-emerald-500/30' };
  }
  return { label: 'FLASH', bg: 'bg-night-cyan/15 text-night-cyan border-night-cyan/30' };
}

export function getNodeIcon(nodeId: string): React.ReactElement {
  switch (nodeId.toLowerCase()) {
    case 'desktop':
      return React.createElement(Monitor, { className: 'w-4 h-4 text-night-blue shrink-0' });
    case 'laptop':
      return React.createElement(Laptop, { className: 'w-4 h-4 text-night-cyan shrink-0' });
    case 'steamdeck':
      return React.createElement(Terminal, { className: 'w-4 h-4 text-night-orange shrink-0' });
    default:
      return React.createElement(Cpu, { className: 'w-4 h-4 text-night-muted shrink-0' });
  }
}
