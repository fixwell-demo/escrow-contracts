import { useState, type ReactNode } from 'react';
import { useDeployment } from '../chain/context.ts';
import { useTransactions } from '../chain/transactions.ts';
import { shortAddress } from '../lib/address.ts';

export function ExplorerLink({ path, children }: { path: string; children: ReactNode }) {
  const { config } = useDeployment();
  if (!config.explorerUrl) return <>{children}</>;
  return (
    <a href={`${config.explorerUrl}/${path}`} target="_blank" rel="noopener noreferrer">
      {children}
    </a>
  );
}

export function Address({ value, name }: { value: string; name: string }) {
  const { config } = useDeployment();
  const [full, setFull] = useState(false);
  const [copied, setCopied] = useState(false);
  const copy = () => {
    // Absent on pages served over plain http; the full address can still be shown.
    if (!('clipboard' in navigator)) return;
    navigator.clipboard.writeText(value).then(
      () => {
        setCopied(true);
        setTimeout(() => {
          setCopied(false);
        }, 1500);
      },
      () => {
        setCopied(false);
      },
    );
  };
  return (
    <span className="address">
      <button
        type="button"
        className="reveal mono"
        aria-expanded={full}
        title={value}
        onClick={() => {
          setFull(!full);
        }}
      >
        {full ? value : shortAddress(value)}
        <span className="sr-only">
          , {full ? 'shorten' : 'show full'} {name} address
        </span>
      </button>
      <button type="button" className="copy" onClick={copy} aria-label={`${copied ? 'Copied' : 'Copy'} ${name} address`}>
        {copied ? 'Copied' : 'Copy'}
      </button>
      <span className="sr-only" role="status">
        {copied ? `${name} address copied` : ''}
      </span>
      {config.explorerUrl && (
        <ExplorerLink path={`address/${value}`}>
          Explorer<span className="sr-only"> page of the {name} address</span>
        </ExplorerLink>
      )}
    </span>
  );
}

/** Says that a value could not be read, and offers to read it again. */
export function ReadError({ what, retry }: { what: string; retry: () => unknown }) {
  return (
    <div className="warning read-error" role="alert">
      <p>{what}</p>
      <button type="button" className="secondary" onClick={() => void retry()}>
        Try again
      </button>
    </div>
  );
}

const PHASES = {
  checking: 'Check your wallet',
  pending: 'Pending',
  unconfirmed: 'Submitted, not confirmed yet',
  confirmed: 'Confirmed',
  failed: 'Failed',
} as const;

/** The live region is always present, so that screen readers announce what appears in it. */
export function TransactionStatus({ scope }: { scope: string }) {
  const { transactions, release } = useTransactions();
  const [asked, setAsked] = useState<number>();
  const shown = transactions[scope];
  return (
    <div aria-live="polite" role="status">
      {shown && (
        <div className={`tx tx-${shown.phase}`}>
          <p>
            <strong>{PHASES[shown.phase]}:</strong> {shown.label}
          </p>
          {shown.message && <p>{shown.message}</p>}
          {shown.hash && (
            <p className="mono">
              <ExplorerLink path={`tx/${shown.hash}`}>{shown.hash}</ExplorerLink>
            </p>
          )}
          {shown.phase === 'unconfirmed' && !shown.released && (
            <>
              <p>
                The network has not confirmed it, and it may still go through. This page keeps checking; this action
                stays off until it knows.
              </p>
              {asked === shown.id ? (
                <div className="warning">
                  <p>
                    <strong>Sending again could do this twice and pay twice.</strong> Check the transaction in your wallet
                    or a block explorer first.
                  </p>
                  <div className="buttons">
                    <button
                      type="button"
                      className="secondary"
                      onClick={() => {
                        setAsked(undefined);
                      }}
                    >
                      Keep waiting
                    </button>
                    <button
                      type="button"
                      onClick={() => {
                        release(scope);
                      }}
                    >
                      Allow sending again
                    </button>
                  </div>
                </div>
              ) : (
                <button
                  type="button"
                  className="secondary"
                  onClick={() => {
                    setAsked(shown.id);
                  }}
                >
                  I want to send it again
                </button>
              )}
            </>
          )}
          {shown.phase === 'unconfirmed' && shown.released && (
            <p className="warning">The earlier transaction may still be mined. Sending again could pay twice.</p>
          )}
        </div>
      )}
    </div>
  );
}

export function Field({
  id,
  label,
  error,
  hint,
  children,
}: {
  id: string;
  label: string;
  error?: string | undefined;
  hint?: string;
  children: ReactNode;
}) {
  return (
    <div className="field">
      <label htmlFor={id}>{label}</label>
      {children}
      {hint && (
        <p className="hint" id={`${id}-hint`}>
          {hint}
        </p>
      )}
      {error && (
        <p className="error" id={`${id}-error`} role="alert">
          {error}
        </p>
      )}
    </div>
  );
}

export function fieldProps(id: string, error: string | undefined, hasHint = false) {
  const described = [hasHint ? `${id}-hint` : '', error ? `${id}-error` : ''].filter(Boolean).join(' ');
  return { id, 'aria-invalid': error !== undefined, 'aria-describedby': described || undefined };
}
