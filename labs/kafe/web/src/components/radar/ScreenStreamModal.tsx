import React from 'react';
import { ExternalLink, Monitor, Pause, Play, RefreshCw, X } from 'lucide-react';

export interface ScreenStreamModalProps {
  nodeId: string;
  activeModalSrc: string | null;
  streamIntervalMs: number;
  isStreamPaused: boolean;
  isFrameLoading: boolean;
  lastFrameTime: string;
  refreshingScreen: string | null;
  onSetStreamIntervalMs: (ms: number) => void;
  onToggleStreamPaused: () => void;
  onRefreshScreen: (nodeId: string, e?: React.MouseEvent) => void;
  onClose: () => void;
}

const STREAM_INTERVAL_OPTIONS_MS = [1000, 1500, 3000];

export const ScreenStreamModal: React.FC<ScreenStreamModalProps> = ({
  nodeId,
  activeModalSrc,
  streamIntervalMs,
  isStreamPaused,
  isFrameLoading,
  lastFrameTime,
  refreshingScreen,
  onSetStreamIntervalMs,
  onToggleStreamPaused,
  onRefreshScreen,
  onClose,
}) => (
  <div className="fixed inset-0 bg-night-bg/85 backdrop-blur-md z-50 flex items-center justify-center p-4 animate-in fade-in duration-150">
    <div className="w-full max-w-5xl bg-night-panel border border-night-border rounded-xl shadow-2xl flex flex-col overflow-hidden font-mono text-xs">
      <div className="px-4 py-2.5 border-b border-night-border flex items-center justify-between bg-night-surface/60 flex-wrap gap-2">
        <div className="flex items-center space-x-2 min-w-0">
          <Monitor className="w-4 h-4 text-night-cyan flex-shrink-0" />
          <span className="font-bold text-night-text uppercase truncate">
            Workstation Live Display: @{nodeId}
          </span>
          <span className="text-[9px] px-1.5 py-0.2 rounded bg-night-green/20 text-night-green font-bold flex items-center gap-1">
            <span
              className={`w-1.5 h-1.5 rounded-full ${
                isStreamPaused ? 'bg-night-yellow' : 'bg-night-green animate-pulse'
              }`}
            />
            {isStreamPaused ? 'PAUSED' : `HD STREAM (${(streamIntervalMs / 1000).toFixed(1)}s)`}
          </span>
          <span className="text-[9px] px-1.5 py-0.2 rounded bg-night-surface text-night-cyan border border-night-border font-mono hidden sm:inline">
            1280px Crisp
          </span>
        </div>

        <div className="flex items-center space-x-2">
          <div className="hidden sm:flex items-center rounded bg-night-surface border border-night-border p-0.5 text-[9px]">
            {STREAM_INTERVAL_OPTIONS_MS.map((ms) => (
              <button
                key={ms}
                onClick={() => onSetStreamIntervalMs(ms)}
                className={`px-1.5 py-0.5 rounded transition-colors ${
                  streamIntervalMs === ms && !isStreamPaused
                    ? 'bg-night-cyan text-night-bg font-bold'
                    : 'text-night-muted hover:text-night-text'
                }`}
                title={`Stream at ${(ms / 1000).toFixed(1)}s interval`}
              >
                {(ms / 1000).toFixed(1)}s
              </button>
            ))}
          </div>

          <button
            onClick={onToggleStreamPaused}
            className={`px-2 py-1 rounded border text-xs flex items-center gap-1 transition-colors ${
              isStreamPaused
                ? 'bg-night-green/20 text-night-green border-night-green/30 hover:bg-night-green/30'
                : 'bg-night-yellow/20 text-night-yellow border-night-yellow/30 hover:bg-night-yellow/30'
            }`}
            title={isStreamPaused ? 'Resume live frame streaming' : 'Pause live streaming'}
          >
            {isStreamPaused ? (
              <>
                <Play className="w-3 h-3 text-night-green fill-night-green" />
                <span>Resume</span>
              </>
            ) : (
              <>
                <Pause className="w-3 h-3 text-night-yellow fill-night-yellow" />
                <span>Pause</span>
              </>
            )}
          </button>

          <button
            onClick={() => onRefreshScreen(nodeId)}
            className="px-2.5 py-1 rounded bg-night-surface hover:bg-night-surface/80 border border-night-border text-night-cyan text-xs flex items-center gap-1"
            title="Capture fresh frame immediately"
          >
            <RefreshCw className={`w-3.5 h-3.5 ${refreshingScreen === nodeId ? 'animate-spin' : ''}`} />
            <span className="hidden sm:inline">Refresh</span>
          </button>

          <a
            href={`/nodes/${nodeId}/screen?quality=high&force=1&t=${Date.now()}`}
            target="_blank"
            rel="noreferrer"
            className="p-1 rounded text-night-muted hover:text-night-text hover:bg-night-surface"
            title="Open raw high-res image in new tab"
          >
            <ExternalLink className="w-4 h-4" />
          </a>

          <button
            onClick={onClose}
            className="p-1 rounded text-night-muted hover:text-night-text hover:bg-night-surface ml-1"
          >
            <X className="w-4 h-4" />
          </button>
        </div>
      </div>

      <div className="relative bg-black flex items-center justify-center p-2 overflow-hidden aspect-video max-h-[75vh]">
        <img
          src={`/nodes/${nodeId}/screen`}
          alt=""
          className="absolute inset-0 w-full h-full object-contain filter blur-sm opacity-40 pointer-events-none"
        />
        <img
          src={activeModalSrc || `/nodes/${nodeId}/screen?quality=high`}
          alt={`Expanded workstation display @${nodeId}`}
          className="relative max-w-full max-h-full object-contain rounded border border-night-border/40 shadow-2xl z-10"
        />
        {isFrameLoading && (
          <div className="absolute top-3 right-3 z-20 flex items-center gap-1 px-1.5 py-0.5 rounded bg-black/70 backdrop-blur-sm border border-white/10 text-[8px] font-mono text-night-cyan">
            <RefreshCw className="w-2.5 h-2.5 animate-spin" />
            <span>Streaming frame...</span>
          </div>
        )}
      </div>

      <div className="px-4 py-2 border-t border-night-border flex items-center justify-between bg-night-surface/40 text-[10px] text-night-muted font-mono">
        <div className="flex items-center gap-2">
          <span>Fast Wayland telemetry stream</span>
          {lastFrameTime && (
            <>
              <span>•</span>
              <span className="text-night-text">Last frame: {lastFrameTime}</span>
            </>
          )}
        </div>
        <button
          onClick={onClose}
          className="px-3 py-1 rounded bg-night-surface hover:bg-night-surface/80 border border-night-border text-night-text text-xs"
        >
          Close
        </button>
      </div>
    </div>
  </div>
);
