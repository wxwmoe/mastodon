export const reactionTrayCache = 'mastodon-wxw-reaction-tray';

export function isReactionTrayRequest(request: Request, url: URL) {
  return (
    url.origin === self.location.origin &&
    url.pathname === '/api/v1/wxw/emoji/reactions' && !url.search &&
    request.method === 'GET' && request.cache === 'default' &&
    request.headers.get('Authorization')?.startsWith('Bearer ') === true &&
    !request.headers.has('If-None-Match') && !request.headers.has('If-Modified-Since')
  );
}

export function isPickerTone(request: Request, url: URL) {
  return (
    url.origin === self.location.origin &&
    request.method === 'GET' && request.cache === 'default' && request.destination === 'image' &&
    /^\/emoji\/270a(?:-1f3f[b-f])?(?:_border)*\.svg$/i.test(url.pathname)
  );
}

export async function revalidateReactionTray(request: Request) {
  let cache: Cache;
  let key: URL;
  let cached: Response | undefined;
  try {
    // Cache Storage retains request headers. Store a credential-free key per session.
    const bearer = request.headers.get('Authorization');
    if (!bearer) return fetch(request);
    const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(bearer));
    key = new URL(request.url);
    const session = Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, '0')).join('');
    key.searchParams.set('session', session);
    cache = await caches.open(reactionTrayCache);
    cached = await cache.match(key);
  } catch {
    return fetch(request);
  }

  const headers = new Headers(request.headers);
  const etag = cached?.headers.get('ETag');
  if (etag) headers.set('If-None-Match', etag);
  const response = await fetch(request, { headers, cache: 'no-store' });
  if (response.status === 304 && cached) return cached;

  if (
    response.status === 200 && response.headers.has('ETag') &&
    response.headers.get('Content-Type')?.includes('application/json') &&
    !response.headers.get('Cache-Control')?.includes('no-store')
  ) {
    await cache.put(key, response.clone()).catch(() => undefined);
  } else {
    await cache.delete(key).catch(() => undefined);
  }
  return response;
}
