import React, { useEffect, useState } from 'react';
import { Activity, Layers, Lock, Radio, RotateCw, Stethoscope, Unlock, Zap } from 'lucide-react';
import type {
  MeshActionResult,
  MeshActionType,
  MeshNode,
  NodeQuotaMatrix,
  SwarmModelsState,
} from '../../types/knot';
import { ActionResultModal } from './ActionResultModal';
import { NodeTelemetryCard } from './NodeTelemetryCard';
import { ScreenStreamModal } from './ScreenStreamModal';
import { TopologyCanvas } from './TopologyCanvas';

export interface TopologyRadarProps {
  nodes: MeshNode[];
  quotas: NodeQuotaMatrix[];
  onTriggerAction?: (action: MeshActionType, target?: string) => Promise<MeshActionResult>;
  models?: SwarmModelsState | null;
  onSelectNodeModel?: (nodeId: string, model: string) => void;
  isDedicatedView?: boolean;
}

const VALID_NODE_ID_PATTERN = /^[a-z0-9_-]+$/i;

function readInitialScreenParam(): string | null {
  if (typeof window === 'undefined') return null;
  const params = new URLSearchParams(window.location.search);
  const screenParam = params.get('screen') || params.get('inspect');
  if (screenParam && VALID_NODE_ID_PATTERN.test(screenParam)) {
    return screenParam.toLowerCase();
  }
  return null;
}

export const TopologyRadar: React.FC<TopologyRadarProps> = ({
  nodes,
  quotas,
  onTriggerAction,
  models,
  onSelectNodeModel,
  isDedicatedView = false,
}) => {
  const [viewSubTab, setViewSubTab] = useState<'canvas' | 'telemetry'>('canvas');
  const [runningAction, setRunningAction] = useState<string | null>(null);
  const [actionResult, setActionResult] = useState<MeshActionResult | null>(null);
  const [isModalOpen, setIsModalOpen] = useState(false);
  const [screenKey, setScreenKey] = useState<number>(() => Date.now());
  const [expandedScreenNode, setExpandedScreenNode] = useState<string | null>(readInitialScreenParam);
  const [refreshingScreen, setRefreshingScreen] = useState<string | null>(null);
  const [streamIntervalMs, setStreamIntervalMs] = useState<number>(1500);
  const [isStreamPaused, setIsStreamPaused] = useState<boolean>(false);
  const [activeModalSrc, setActiveModalSrc] = useState<string | null>(null);
  const [lastFrameTime, setLastFrameTime] = useState<string>('');
  const [isFrameLoading, setIsFrameLoading] = useState<boolean>(false);

  useEffect(() => {
    const timer = setInterval(() => setScreenKey(Date.now()), 10000);
    return () => clearInterval(timer);
  }, []);

  useEffect(() => {
    if (!expandedScreenNode) {
      setActiveModalSrc(null);
      return;
    }

    const initialUrl = `/nodes/${expandedScreenNode}/screen?quality=high&t=${Date.now()}`;
    setActiveModalSrc(initialUrl);
    setLastFrameTime(new Date().toLocaleTimeString());

    if (isStreamPaused) return;

    const timer = setInterval(() => {
      const nextUrl = `/nodes/${expandedScreenNode}/screen?quality=high&t=${Date.now()}`;
      setIsFrameLoading(true);
      const img = new Image();
      img.src = nextUrl;
      img.onload = () => {
        setActiveModalSrc(nextUrl);
        setLastFrameTime(new Date().toLocaleTimeString());
        setIsFrameLoading(false);
      };
      img.onerror = () => {
        setIsFrameLoading(false);
      };
    }, streamIntervalMs);

    return () => clearInterval(timer);
  }, [expandedScreenNode, isStreamPaused, streamIntervalMs]);

  useEffect(() => {
    const screenParam = readInitialScreenParam();
    if (screenParam) {
      setExpandedScreenNode(screenParam);
    }
  }, []);

  const handleOpenScreenModal = (nodeId: string) => {
    setExpandedScreenNode(nodeId);
    if (typeof window !== 'undefined') {
      const url = new URL(window.location.href);
      url.searchParams.set('screen', nodeId);
      window.history.replaceState({}, '', url.toString());
    }
  };

  const handleCloseScreenModal = () => {
    setExpandedScreenNode(null);
    if (typeof window !== 'undefined') {
      const url = new URL(window.location.href);
      url.searchParams.delete('screen');
      url.searchParams.delete('inspect');
      window.history.replaceState({}, '', url.toString());
    }
  };

  const handleRefreshScreen = async (nodeId: string, e?: React.MouseEvent) => {
    if (e) e.stopPropagation();
    setRefreshingScreen(nodeId);
    try {
      const qualityParam = expandedScreenNode === nodeId ? '&quality=high' : '';
      const url = `/nodes/${nodeId}/screen?force=1${qualityParam}&t=${Date.now()}`;
      const res = await fetch(url);
      if (!res.ok) {
        console.warn(`Failed to refresh node screen for ${nodeId}: HTTP ${res.status} ${res.statusText}`);
      }
      setScreenKey(Date.now());
      if (expandedScreenNode === nodeId) {
        setActiveModalSrc(url);
        setLastFrameTime(new Date().toLocaleTimeString());
      }
    } catch (err) {
      console.warn(`Failed to refresh node screen for ${nodeId}:`, err);
    } finally {
      setTimeout(() => setRefreshingScreen(null), 400);
    }
  };

  const handleAction = async (action: MeshActionType, target = '--all') => {
    if (!onTriggerAction || runningAction) return;
    setRunningAction(`${action}:${target}`);
    try {
      const res = await onTriggerAction(action, target);
      setActionResult(res);
      setIsModalOpen(true);
    } catch (err) {
      console.warn(`Failed to execute mesh action ${action}:`, err);
      setActionResult({ action, target, ok: false, exit_code: 1, output: String(err) });
      setIsModalOpen(true);
    } finally {
      setRunningAction(null);
    }
  };

  const getQuotaForNode = (nodeId: string) => quotas.find((q) => q.node_id === nodeId);

  return (
    <div className="flex flex-col h-full min-h-0 glass rounded-xl border border-night-border overflow-hidden relative">
      <div className="flex-none px-3.5 py-2 border-b border-night-border flex items-center justify-between bg-night-panel/60">
        <div className="flex items-center space-x-2">
          <Radio className="w-3.5 h-3.5 text-night-cyan animate-pulse" />
          <h2 className="text-xs font-bold tracking-wider text-night-blue uppercase">Topology Radar</h2>
          <div className="flex items-center gap-1 bg-night-black/60 p-0.5 rounded-lg border border-night-border/60 ml-2">
            <button
              type="button"
              onClick={() => setViewSubTab('canvas')}
              className={`px-2 py-0.5 rounded text-[10px] font-mono transition-all flex items-center gap-1 ${
                viewSubTab === 'canvas'
                  ? 'bg-night-cyan/20 text-night-cyan border border-night-cyan/40 shadow-xs'
                  : 'text-night-muted hover:text-night-text'
              }`}
            >
              <Layers className="w-3 h-3" />
              Canvas
            </button>
            <button
              type="button"
              onClick={() => setViewSubTab('telemetry')}
              className={`px-2 py-0.5 rounded text-[10px] font-mono transition-all flex items-center gap-1 ${
                viewSubTab === 'telemetry'
                  ? 'bg-night-cyan/20 text-night-cyan border border-night-cyan/40 shadow-xs'
                  : 'text-night-muted hover:text-night-text'
              }`}
            >
              <Activity className="w-3 h-3" />
              Telemetry
            </button>
          </div>
        </div>
        <div className="flex items-center gap-2 text-[10px] font-mono text-night-muted">
          <span className="inline-flex items-center gap-1 text-night-green">
            <span className="w-1.5 h-1.5 rounded-full bg-night-green animate-ping" />
            {nodes.filter((n) => n.status === 'ONLINE').length}/{nodes.length} ONLINE
          </span>
          <span>•</span>
          <span className="hidden sm:inline">3-TIER MESH</span>
        </div>
      </div>

      {viewSubTab === 'canvas' ? (
        <div className="flex-1 min-h-0 overflow-hidden p-2">
          <TopologyCanvas nodes={nodes} onOpenScreenModal={(nid) => handleOpenScreenModal(nid)} />
        </div>
      ) : (
        <>
          {onTriggerAction && (
            <div className="flex-none px-2.5 py-1.5 border-b border-night-border/70 bg-night-panel/40">
              <div className="flex items-center justify-between mb-1">
                <span className="text-[9px] font-mono font-bold text-night-blue uppercase tracking-wider flex items-center gap-1">
                  <Zap className="w-3 h-3 text-night-yellow" />
                  Quick Action Deck
                </span>
                {runningAction && (
                  <span className="text-[9px] font-mono text-night-cyan animate-pulse">Executing...</span>
                )}
              </div>

              <div className={`grid gap-1.5 ${isDedicatedView ? 'grid-cols-2 lg:grid-cols-4' : 'grid-cols-4 gap-1'}`}>
                <button
                  onClick={() => handleAction('restart_kvm')}
                  disabled={Boolean(runningAction)}
                  className="flex items-center justify-center gap-1 px-1.5 py-1 rounded bg-night-surface hover:bg-night-surface/80 border border-night-border text-night-text text-[9px] font-mono hover:border-night-cyan/50 transition-all disabled:opacity-50"
                  title="Restart Deskflow KVM server and clients across the entire mesh"
                >
                  <RotateCw
                    className={`w-3 h-3 text-night-cyan shrink-0 ${
                      runningAction === 'restart_kvm:--all' ? 'animate-spin' : ''
                    }`}
                  />
                  <span className="truncate">{isDedicatedView ? 'Restart KVM' : 'KVM'}</span>
                </button>
                <button
                  onClick={() => handleAction('doctor')}
                  disabled={Boolean(runningAction)}
                  className="flex items-center justify-center gap-1 px-1.5 py-1 rounded bg-night-surface hover:bg-night-surface/80 border border-night-border text-night-text text-[9px] font-mono hover:border-night-green/50 transition-all disabled:opacity-50"
                  title="Run comprehensive Knot mesh, portal, and KVM diagnosis"
                >
                  <Stethoscope
                    className={`w-3 h-3 text-night-green shrink-0 ${
                      runningAction === 'doctor:--all' ? 'animate-pulse' : ''
                    }`}
                  />
                  <span className="truncate">{isDedicatedView ? 'Mesh Doctor' : 'Doctor'}</span>
                </button>
                <button
                  onClick={() => handleAction('screen_lock')}
                  disabled={Boolean(runningAction)}
                  className="flex items-center justify-center gap-1 px-1.5 py-1 rounded bg-night-surface hover:bg-night-surface/80 border border-night-border text-night-text text-[9px] font-mono hover:border-night-yellow/50 transition-all disabled:opacity-50"
                  title="Lock screens across the entire mesh"
                >
                  <Lock className="w-3 h-3 text-night-yellow shrink-0" />
                  <span className="truncate">{isDedicatedView ? 'Lock Mesh' : 'Lock'}</span>
                </button>
                <button
                  onClick={() => handleAction('screen_unlock')}
                  disabled={Boolean(runningAction)}
                  className="flex items-center justify-center gap-1 px-1.5 py-1 rounded bg-night-surface hover:bg-night-surface/80 border border-night-border text-night-text text-[9px] font-mono hover:border-night-cyan/50 transition-all disabled:opacity-50"
                  title="Unlock screens across the entire mesh"
                >
                  <Unlock className="w-3 h-3 text-night-cyan shrink-0" />
                  <span className="truncate">{isDedicatedView ? 'Unlock Mesh' : 'Unlock'}</span>
                </button>
              </div>
            </div>
          )}

          <div
            className={`flex-1 min-h-0 overflow-y-auto p-2.5 overscroll-contain scrollbar-subtle ${
              isDedicatedView ? 'grid grid-cols-1 lg:grid-cols-3 gap-3.5 space-y-0' : 'space-y-2.5'
            }`}
          >
            {nodes.map((node) => (
              <NodeTelemetryCard
                key={node.node_id}
                node={node}
                nodeQuota={getQuotaForNode(node.node_id)}
                models={models}
                isDedicatedView={isDedicatedView}
                screenKey={screenKey}
                refreshingScreen={refreshingScreen}
                onSelectNodeModel={onSelectNodeModel}
                onRefreshScreen={handleRefreshScreen}
                onOpenScreenModal={handleOpenScreenModal}
              />
            ))}
          </div>
        </>
      )}

      {expandedScreenNode && (
        <ScreenStreamModal
          nodeId={expandedScreenNode}
          activeModalSrc={activeModalSrc}
          streamIntervalMs={streamIntervalMs}
          isStreamPaused={isStreamPaused}
          isFrameLoading={isFrameLoading}
          lastFrameTime={lastFrameTime}
          refreshingScreen={refreshingScreen}
          onSetStreamIntervalMs={(ms) => {
            setStreamIntervalMs(ms);
            setIsStreamPaused(false);
          }}
          onToggleStreamPaused={() => setIsStreamPaused((paused) => !paused)}
          onRefreshScreen={handleRefreshScreen}
          onClose={handleCloseScreenModal}
        />
      )}

      {isModalOpen && actionResult && (
        <ActionResultModal actionResult={actionResult} onClose={() => setIsModalOpen(false)} />
      )}
    </div>
  );
};
