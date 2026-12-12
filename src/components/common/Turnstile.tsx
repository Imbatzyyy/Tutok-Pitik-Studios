import { useState, useEffect, useRef } from 'react';

const authKey = import.meta.env.VITE_TURNSTILE_SITE_KEY?.trim();
type Challenge = {
  render: (element: HTMLElement, opts: Record<string, unknown>) => string;
  remove: (id: string) => void;
};
const api = () => (window as Window & { turnstile?: Challenge }).turnstile;
let loading: Promise<void> | undefined;
function load() {
  if (api()) return Promise.resolve();
  if (!loading)
    loading = new Promise<void>((resolve, reject) => {
      const script = document.createElement('script');
      script.src = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit';
      script.async = true;
      script.onload = () => resolve();
      script.onerror = () => {
        loading = undefined;
        script.remove();
        reject(new Error('Challenge unavailable'));
      };
      document.head.appendChild(script);
    });
  return loading;
}
export function useChallenge(screen: string, action?: 'inquiry' | 'reserve') {
  const sitekey = action ? import.meta.env.VITE_FORMS_TURNSTILE_SITE_KEY?.trim() : authKey;
  const [token, setToken] = useState('');
  const [generation, change] = useState(0);
  const reset = () => {
    setToken('');
    change((n) => n + 1);
  };
  useEffect(() => {
    setToken('');
  }, [screen]);
  return {
    token: token || undefined,
    reset,
    pending: !!sitekey && !token,
    widget: sitekey ? (
      <ChallengeBox
        key={screen + generation}
        action={action}
        sitekey={sitekey}
        update={setToken}
        retry={reset}
      />
    ) : null,
  };
}
function ChallengeBox({
  update,
  retry,
  sitekey,
  action,
}: {
  sitekey: string;
  action?: string;
  update: (token: string) => void;
  retry: () => void;
}) {
  const element = useRef<HTMLDivElement>(null);
  const [failed, setFailed] = useState(false);
  const [size, setSize] = useState<'compact' | 'flexible'>();
  useEffect(() => {
    const node = element.current;
    if (!node) return;
    // Cloudflare's flexible widget needs 300px inside the form, excluding padding.
    const measure = () => setSize(node.clientWidth < 300 ? 'compact' : 'flexible');
    measure();
    if (typeof ResizeObserver === 'undefined') return;
    const observer = new ResizeObserver(measure);
    observer.observe(node);
    return () => observer.disconnect();
  }, []);
  useEffect(() => {
    if (!size) return;
    update('');
    setFailed(false);
    let active = true;
    let id: string | undefined;
    const fail = () => {
      if (active) {
        setFailed(true);
        update('');
      }
    };
    const timer = setTimeout(fail, 25000);
    void load()
      .then(() => {
        if (!active || !element.current) return;
        const challenge = api();
        if (!challenge) return fail();
        clearTimeout(timer);
        id = challenge.render(element.current, {
          sitekey,
          size,
          ...(action ? { action, 'response-field': false } : {}),
          theme: 'auto',
          callback: (t: string) => {
            if (active) {
              setFailed(false);
              update(t);
            }
          },
          'expired-callback': () => {
            if (active) update('');
          },
          'error-callback': fail,
          'timeout-callback': fail,
        });
      })
      .catch(fail);
    return () => {
      active = false;
      clearTimeout(timer);
      if (id) api()?.remove(id);
    };
  }, [update, size, sitekey, action]);
  return (
    <div style={{ minWidth: 0 }}>
      <div ref={element} style={{ minWidth: 0, textAlign: 'center' }} />
      {failed && (
        <p role="alert">
          Verification unavailable.{' '}
          <button type="button" className="btn-link" onClick={retry}>
            Try again
          </button>
        </p>
      )}
    </div>
  );
}
