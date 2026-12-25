import React from 'react';
import { AlertTriangle, CheckCircle2, X } from 'lucide-react';
import type { MeshActionResult } from '../../types/knot';

export interface ActionResultModalProps {
  actionResult: MeshActionResult;
  onClose: () => void;
}

export const ActionResultModal: React.FC<ActionResultModalProps> = ({ actionResult, onClose }) => (
  <div className="absolute inset-0 bg-night-bg/85 backdrop-blur-sm z-50 flex items-center justify-center p-3 animate-in fade-in duration-150">
    <div className="w-full max-h-[85%] bg-night-panel border border-night-border rounded-xl shadow-2xl flex flex-col overflow-hidden font-mono text-xs">
      <div className="px-3.5 py-2.5 border-b border-night-border flex items-center justify-between bg-night-surface/60">
        <div className="flex items-center space-x-2 min-w-0">
          {actionResult.ok ? (
            <CheckCircle2 className="w-4 h-4 text-night-green flex-shrink-0" />
          ) : (
            <AlertTriangle className="w-4 h-4 text-night-red flex-shrink-0" />
          )}
          <span className="font-bold text-night-text uppercase truncate">
            Action: {actionResult.action}
          </span>
          <span
            className={`text-[9px] px-1.5 py-0.2 rounded font-bold flex-shrink-0 ${
              actionResult.ok ? 'bg-night-green/20 text-night-green' : 'bg-night-red/20 text-night-red'
            }`}
          >
            {actionResult.ok ? 'SUCCESS' : `EXIT ${actionResult.exit_code}`}
          </span>
        </div>
        <button
          onClick={onClose}
          className="p-1 rounded text-night-muted hover:text-night-text hover:bg-night-surface ml-2"
        >
          <X className="w-4 h-4" />
        </button>
      </div>

      <div className="flex-1 overflow-y-auto p-3 bg-night-bg/95 font-mono text-[11px] leading-relaxed text-night-text select-text">
        <pre className="whitespace-pre-wrap break-all font-mono">
          {actionResult.output || '(No output returned)'}
        </pre>
      </div>

      <div className="px-3 py-2 border-t border-night-border flex justify-end bg-night-surface/40">
        <button
          onClick={onClose}
          className="px-3 py-1 rounded bg-night-surface hover:bg-night-surface/80 border border-night-border text-night-text text-xs"
        >
          Dismiss
        </button>
      </div>
    </div>
  </div>
);
