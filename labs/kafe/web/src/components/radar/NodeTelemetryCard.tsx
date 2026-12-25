import React from 'react';
import { Monitor, RefreshCw, Sparkles } from 'lucide-react';
import type { MeshNode, NodeQuotaGroup, NodeQuotaMatrix, SwarmModelsState } from '../../types/knot';
import { DEFAULT_MODEL_ID, groupModelsByDepth } from '../../utils/models';
import { formatTokenExpiry, getModelBadge, getNodeIcon } from './radarHelpers';

export interface NodeTelemetryCardProps {
  node: MeshNode;
  nodeQuota?: NodeQuotaMatrix;
  models?: SwarmModelsState | null;
  isDedicatedView: boolean;
  screenKey: number;
  refreshingScreen: string | null;
  onSelectNodeModel?: (nodeId: string, model: string) => void;
  onRefreshScreen: (nodeId: string, e?: React.MouseEvent) => void;
  onOpenScreenModal: (nodeId: string) => void;
}

const quotaBarColor = (pct: number): string => {
  if (pct > 50) return 'bg-night-green';
  if (pct > 20) return 'bg-night-yellow';
  return 'bg-night-red';
};

interface ModelSelectorRowProps {
  nodeId: string;
  assignedModel: string;
  models?: SwarmModelsState | null;
  onSelectNodeModel?: (nodeId: string, model: string) => void;
  compact: boolean;
}

const ModelSelectorRow: React.FC<ModelSelectorRowProps> = ({
  nodeId,
  assignedModel,
  models,
  onSelectNodeModel,
  compact,
}) => {
  const badge = getModelBadge(assignedModel);
  const textSize = compact ? 'text-[9px]' : 'text-[10px]';

  return (
    <div
      className={
        compact
          ? 'flex-1 min-w-0 p-0.5 px-1.5 rounded bg-night-surface/60 border border-night-border/60 flex items-center gap-1 text-[9px]'
          : 'mb-1.5 p-1 rounded bg-night-surface/60 border border-night-border/60 flex items-center gap-1.5 text-[10px]'
      }
    >
      <Sparkles className={compact ? 'w-2.5 h-2.5 text-night-cyan shrink-0' : 'w-3 h-3 text-night-cyan shrink-0'} />
      <div className="flex-1 min-w-0">
        {models && onSelectNodeModel ? (
          <select
            value={assignedModel}
            onChange={(e) => onSelectNodeModel(nodeId, e.target.value)}
            className={`w-full bg-transparent text-night-text ${textSize} font-mono font-medium focus:outline-none cursor-pointer truncate`}
            title={`Change model for @${nodeId}`}
          >
            {groupModelsByDepth(models.available_models).map((group) => (
              <optgroup
                key={group.groupName}
                label={group.groupName}
                className={`bg-night-panel text-night-cyan font-bold ${textSize}`}
              >
                {group.models.map((m) => (
                  <option
                    key={m.id}
                    value={m.id}
                    className="bg-night-surface text-night-text font-normal font-mono"
                  >
                    {m.shortLabel}
                  </option>
                ))}
              </optgroup>
            ))}
          </select>
        ) : (
          <span className={`${textSize} font-mono text-night-text truncate block`}>{assignedModel}</span>
        )}
      </div>
      <span
        className={`${compact ? 'text-[7px] py-0.1' : 'text-[8px] py-0.2'} font-mono font-bold px-1 rounded border shrink-0 ${badge.bg}`}
      >
        {badge.label}
      </span>
    </div>
  );
};

interface CapabilitiesRowProps {
  node: MeshNode;
  compact: boolean;
}

const CapabilitiesRow: React.FC<CapabilitiesRowProps> = ({ node, compact }) => {
  const primaryCap = node.capabilities[0] === 'any' && node.capabilities[1]
    ? node.capabilities[1]
    : node.capabilities[0];

  return (
    <div
      className={`relative group/caps ${
        compact ? 'mt-1.5 pt-1 text-[8px]' : 'mt-2 pt-1.5 text-[9px]'
      } border-t border-night-border/30 flex items-center justify-between font-mono`}
    >
      <div className="flex items-center gap-1 min-w-0">
        <span className={`text-night-muted ${compact ? 'text-[7px]' : 'text-[8px]'} uppercase tracking-wider`}>
          Role:
        </span>
        <span
          className={`px-1.5 py-0.2 rounded bg-night-cyan/10 text-night-cyan border border-night-cyan/30 text-[8px] font-semibold truncate ${
            compact ? 'max-w-[120px]' : 'max-w-[130px]'
          }`}
        >
          {primaryCap}
        </span>
        {node.capabilities.length > 1 && (
          <span
            className={`px-1 py-0.2 rounded bg-night-surface text-night-muted border border-night-border ${
              compact ? 'text-[7px]' : 'text-[8px]'
            } cursor-help`}
          >
            +{node.capabilities.length - 1}
          </span>
        )}
      </div>

      {compact && (
        <span className="text-night-muted text-[8px] shrink-0">
          KVM: <strong className="text-night-text font-normal">{node.kvm_status || 'IDLE'}</strong>
        </span>
      )}

      <div className="absolute left-0 bottom-full mb-1 hidden group-hover/caps:flex flex-wrap gap-1 p-2 bg-night-panel/95 backdrop-blur-md border border-night-border/90 rounded-lg shadow-2xl z-30 max-w-[280px]">
        <div className="w-full text-[8px] uppercase tracking-wider text-night-muted pb-1 mb-1 border-b border-night-border/50 flex justify-between">
          <span>Capabilities (@{node.node_id})</span>
          <span>{node.capabilities.length} tags</span>
        </div>
        {node.capabilities.map((cap) => (
          <span
            key={cap}
            className="text-[8px] font-mono px-1 py-0.2 rounded bg-night-surface text-night-cyan border border-night-border/70"
          >
            {cap}
          </span>
        ))}
      </div>
    </div>
  );
};

const QuotaMeter: React.FC<{ label: string; pct: number; resetIn: string; compact: boolean }> = ({
  label,
  pct,
  resetIn,
  compact,
}) => (
  <div>
    <div className={`flex items-center justify-between text-night-muted ${compact ? 'mb-0.5' : ''}`}>
      <span>
        {label} <strong className="text-night-text font-semibold">{pct}%</strong>
      </span>
      <span className={compact ? 'text-night-muted/70' : 'text-[8px] text-night-muted/80'}>{resetIn}</span>
    </div>
    <div className={`w-full h-1 bg-night-surface rounded-full overflow-hidden ${compact ? '' : 'mt-1'}`}>
      <div
        className={`h-full transition-all duration-500 ${quotaBarColor(pct)}`}
        style={{ width: `${Math.max(4, pct)}%` }}
      />
    </div>
  </div>
);

const QuotaSection: React.FC<{ quota?: NodeQuotaGroup; compact: boolean }> = ({ quota, compact }) => {
  if (!quota) {
    return (
      <div className="text-[8px] font-mono text-night-muted italic pt-1 border-t border-night-border/30">
        Awaiting quota sync...
      </div>
    );
  }

  if (compact) {
    return (
      <div className="grid grid-cols-2 gap-2 pt-1 border-t border-night-border/30 text-[8px] font-mono">
        <QuotaMeter label="5h:" pct={quota.five_hour.pct} resetIn={quota.five_hour.next_reset_in} compact />
        <QuotaMeter label="Wk:" pct={quota.weekly.pct} resetIn={quota.weekly.next_reset_in} compact />
      </div>
    );
  }

  return (
    <div className="space-y-1.5 pt-1.5 border-t border-night-border/40 text-[9px] font-mono">
      <QuotaMeter
        label="5h Limit:"
        pct={quota.five_hour.pct}
        resetIn={quota.five_hour.next_reset_in}
        compact={false}
      />
      <QuotaMeter
        label="Weekly:"
        pct={quota.weekly.pct}
        resetIn={quota.weekly.next_reset_in}
        compact={false}
      />
    </div>
  );
};

export const NodeTelemetryCard: React.FC<NodeTelemetryCardProps> = ({
  node,
  nodeQuota,
  models,
  isDedicatedView,
  screenKey,
  refreshingScreen,
  onSelectNodeModel,
  onRefreshScreen,
  onOpenScreenModal,
}) => {
  const geminiQuota = nodeQuota?.groups['gemini'] || nodeQuota?.groups['default'];
  const nodeAccount = node.account || nodeQuota?.account;
  const assignedModel =
    node.selected_model ||
    models?.node_models[node.node_id] ||
    models?.default_model ||
    DEFAULT_MODEL_ID;

  const statusBadgeClass =
    node.status === 'ONLINE'
      ? 'bg-night-green/20 text-night-green border border-night-green/30'
      : 'bg-night-red/20 text-night-red border border-night-red/30';

  if (isDedicatedView) {
    return (
      <div className="glass-card rounded-lg p-2.5 border border-night-border/70 hover:border-night-blue/40 transition-colors">
        <div className="flex items-center justify-between gap-1.5 pb-1.5 mb-1.5 border-b border-night-border/50">
          <div className="flex items-center gap-1.5 min-w-0">
            {getNodeIcon(node.node_id)}
            <span className="font-mono text-xs font-bold text-night-text uppercase truncate">{node.node_id}</span>
            <span className={`text-[8px] px-1 py-0.2 rounded font-mono font-bold ${statusBadgeClass}`}>
              {node.status}
            </span>
          </div>
          <div className="flex items-center gap-2 text-[9px] font-mono text-night-muted shrink-0">
            <span className="text-night-text font-medium">{node.ip}</span>
            <span className="text-night-muted/80">{node.ping_ms}ms</span>
          </div>
        </div>

        <ModelSelectorRow
          nodeId={node.node_id}
          assignedModel={assignedModel}
          models={models}
          onSelectNodeModel={onSelectNodeModel}
          compact={false}
        />

        {nodeAccount?.email && (
          <div className="mb-1.5 p-1.5 rounded bg-night-surface/50 border border-night-border/50 flex items-center gap-2 text-[10px]">
            <div className="relative w-6 h-6 rounded-full overflow-hidden shrink-0 border border-night-cyan/60">
              {nodeAccount.picture ? (
                <img
                  src={nodeAccount.picture}
                  alt=""
                  className="w-full h-full object-cover"
                  referrerPolicy="no-referrer"
                />
              ) : (
                <div className="w-full h-full bg-night-surface flex items-center justify-center text-night-cyan font-mono text-[9px] font-bold">
                  {(nodeAccount.name || node.node_id)[0].toUpperCase()}
                </div>
              )}
            </div>
            <div className="min-w-0 flex-1 flex items-center justify-between gap-1">
              <div className="truncate">
                <span className="font-semibold text-night-text text-[10px] block truncate leading-tight">
                  {nodeAccount.name || nodeAccount.email.split('@')[0]}
                </span>
                <span className="text-[8px] text-night-muted font-mono truncate block">{nodeAccount.email}</span>
              </div>
              <div className="text-right shrink-0">
                <span className="text-[8px] font-mono font-bold px-1 py-0.2 rounded bg-purple-500/15 text-purple-300 border border-purple-500/30 block mb-0.5">
                  {nodeAccount.subscription || 'Google AI Pro'}
                </span>
                {nodeAccount.token_expiry && (
                  <span className="text-[8px] font-mono text-night-cyan block">
                    ref {formatTokenExpiry(nodeAccount.token_expiry)}
                  </span>
                )}
              </div>
            </div>
          </div>
        )}

        <div className="flex items-center gap-1 mb-1.5 text-[8px] font-mono flex-wrap">
          {node.power && (
            <>
              <span
                className={`px-1 py-0.2 rounded border font-medium ${
                  node.power.on_ac
                    ? 'bg-night-green/10 text-night-green border-night-green/30'
                    : 'bg-night-orange/10 text-night-orange border-night-orange/30'
                }`}
              >
                {node.power.on_ac ? '⚡ MAINS' : '🔋 BATT'}
              </span>
              {node.power.sleep_inhibited && (
                <span className="px-1 py-0.2 rounded bg-night-yellow/10 text-night-yellow border border-night-yellow/30 font-semibold">
                  🛡️ SLEEP LOCK
                </span>
              )}
              {node.power.is_executing_task && (
                <span className="px-1 py-0.2 rounded bg-night-cyan/10 text-night-cyan border border-night-cyan/30 animate-pulse">
                  RUNNING
                </span>
              )}
            </>
          )}
          <span className="ml-auto text-night-muted text-[9px]">
            KVM: <strong className="text-night-text font-normal">{node.kvm_status || 'IDLE'}</strong>
          </span>
        </div>

        <QuotaSection quota={geminiQuota} compact={false} />

        <div className="mt-2 pt-1.5 border-t border-night-border/40">
          <div className="flex items-center justify-between mb-1 text-[9px] font-mono">
            <div className="flex items-center gap-1 text-night-muted">
              <Monitor className="w-3 h-3 text-night-cyan" />
              <span className="uppercase tracking-wider">Display</span>
            </div>
            <div className="flex items-center gap-1.5">
              <button
                onClick={(e) => onRefreshScreen(node.node_id, e)}
                className="text-night-muted hover:text-night-cyan transition-colors"
                title="Force refresh workstation screen capture"
              >
                <RefreshCw
                  className={`w-2.5 h-2.5 ${refreshingScreen === node.node_id ? 'animate-spin text-night-cyan' : ''}`}
                />
              </button>
              <button
                onClick={() => onOpenScreenModal(node.node_id)}
                className="text-[8px] text-night-cyan hover:underline font-mono"
              >
                Expand
              </button>
            </div>
          </div>
          <div
            onClick={() => onOpenScreenModal(node.node_id)}
            className="relative aspect-video rounded-lg overflow-hidden bg-black/90 border border-night-border/80 hover:border-night-cyan shadow-[0_0_15px_rgba(0,0,0,0.5)] hover:shadow-[0_0_15px_rgba(6,182,212,0.2)] transition-all cursor-pointer group/screen"
          >
            <img
              src={`/nodes/${node.node_id}/screen?t=${screenKey}`}
              alt={`Workstation display @${node.node_id}`}
              className="w-full h-full object-cover group-hover/screen:scale-105 transition-transform duration-300"
              loading="eager"
            />
            <div className="absolute top-1.5 left-1.5 flex items-center gap-1 px-1.5 py-0.5 rounded bg-black/70 backdrop-blur-sm border border-white/10 text-[8px] font-mono">
              <span className="w-1.5 h-1.5 rounded-full bg-night-green animate-pulse" />
              <span className="text-white font-medium">LIVE</span>
            </div>
            <div className="absolute inset-0 bg-gradient-to-t from-night-bg/90 via-transparent to-transparent opacity-0 group-hover/screen:opacity-100 transition-opacity flex items-end justify-between p-2">
              <span className="text-[9px] font-mono text-night-cyan font-bold">Inspect Screen</span>
              <span className="text-[8px] font-mono text-night-muted">Click to enlarge</span>
            </div>
          </div>
        </div>

        <CapabilitiesRow node={node} compact={false} />
      </div>
    );
  }

  return (
    <div className="glass-card rounded-lg border border-night-border/70 hover:border-night-blue/40 transition-colors p-2">
      <div className="flex items-center justify-between gap-1 pb-1 mb-1 border-b border-night-border/40">
        <div className="flex items-center gap-1.5 min-w-0">
          {getNodeIcon(node.node_id)}
          <span className="font-mono text-xs font-bold text-night-text uppercase truncate">{node.node_id}</span>
          <span className={`text-[8px] px-1 py-0.2 rounded font-mono font-bold ${statusBadgeClass}`}>
            {node.status}
          </span>
          <span className="text-[9px] font-mono text-night-muted truncate hidden sm:inline">{node.ip}</span>
        </div>
        <div className="flex items-center gap-1.5 text-[9px] font-mono shrink-0">
          {node.power && (
            <span
              className={`px-1 py-0.2 rounded border text-[8px] font-medium ${
                node.power.on_ac
                  ? 'bg-night-green/10 text-night-green border-night-green/30'
                  : 'bg-night-orange/10 text-night-orange border-night-orange/30'
              }`}
              title={node.power.on_ac ? 'Mains AC Power' : 'Battery Power'}
            >
              {node.power.on_ac ? '⚡' : '🔋'}
            </span>
          )}
          <span className="text-night-muted/80">{node.ping_ms}ms</span>
        </div>
      </div>

      <div className="flex items-center gap-1.5 mb-1.5">
        <ModelSelectorRow
          nodeId={node.node_id}
          assignedModel={assignedModel}
          models={models}
          onSelectNodeModel={onSelectNodeModel}
          compact
        />

        {nodeAccount?.email && (
          <div
            className="relative group/acc shrink-0 flex items-center gap-1 p-0.5 px-1.5 rounded bg-night-surface/50 border border-night-border/50 text-[9px] font-mono cursor-help"
            title={nodeAccount.email}
          >
            <div className="w-4 h-4 rounded-full overflow-hidden shrink-0 border border-night-cyan/60">
              {nodeAccount.picture ? (
                <img
                  src={nodeAccount.picture}
                  alt=""
                  className="w-full h-full object-cover"
                  referrerPolicy="no-referrer"
                />
              ) : (
                <div className="w-full h-full bg-night-surface flex items-center justify-center text-night-cyan text-[7px] font-bold">
                  {(nodeAccount.name || node.node_id)[0].toUpperCase()}
                </div>
              )}
            </div>
            <span className="text-[8px] text-night-text font-medium truncate max-w-[50px]">
              {nodeAccount.name?.split(' ')[0] || nodeAccount.email.split('@')[0]}
            </span>
            <span className="text-[7px] px-1 py-0.1 rounded bg-purple-500/15 text-purple-300 border border-purple-500/30 font-bold">
              {nodeAccount.subscription?.includes('Pro') ? 'Pro' : 'AI'}
            </span>
            <div className="absolute right-0 bottom-full mb-1 hidden group-hover/acc:block p-2 bg-night-panel/95 backdrop-blur-md border border-night-border rounded-lg shadow-xl z-30 min-w-[180px] text-[8px]">
              <div className="font-bold text-night-text">{nodeAccount.name || 'Swarm Account'}</div>
              <div className="text-night-muted">{nodeAccount.email}</div>
              <div className="text-night-cyan mt-1">Tier: {nodeAccount.subscription || 'Google AI Pro'}</div>
              {nodeAccount.token_expiry && (
                <div className="text-night-muted mt-0.5">Expires in: {formatTokenExpiry(nodeAccount.token_expiry)}</div>
              )}
            </div>
          </div>
        )}
      </div>

      <QuotaSection quota={geminiQuota} compact />
      <CapabilitiesRow node={node} compact />
    </div>
  );
};
