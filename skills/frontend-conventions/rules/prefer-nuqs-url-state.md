# Prefer nuqs for URL state

**Prerequisite:** Only check this rule if the diff contains `decodeScalar`, `decodeList`, `decodeInteger`, `decodeSorts`, `URLSearchParams`, or `location.query`.

Use [nuqs](https://nuqs.dev/) for URL state management. See the [Sentry URL State docs](https://develop.sentry.dev/frontend/url-state/) for full guidance.

## Why

nuqs provides type-safe, `useState`-like API that syncs with the URL, handles un-parseable values gracefully, supports defaults, and throttles URL updates out of the box.

## Examples

```tsx
import {parseAsInteger, useQueryState} from 'nuqs';

// bad — legacy decode helpers
import {decodeScalar} from 'sentry/utils/queryString';
const cursor = decodeScalar(location.query.cursor);

// good
const [cursor, setCursor] = useQueryState('cursor');

// bad — manual integer parsing
const page = parseInt(location.query.page ?? '1', 10);

// good
const [page, setPage] = useQueryState('page', parseAsInteger);
```

### Arrays

For array values represented as multiple URL params (e.g. `?project=1&project=2`), use `parseAsNativeArrayOf`:

```tsx
import {parseAsInteger, parseAsNativeArrayOf, useQueryState} from 'nuqs';

// bad
const projects = decodeList(location.query.project);

// good
const [projects, setProjects] = useQueryState('project', parseAsNativeArrayOf(parseAsInteger));
```

For comma-separated arrays (`?project=1,2,3`), use `parseAsArrayOf`:

```tsx
const [projects, setProjects] = useQueryState('project', parseAsArrayOf(parseAsInteger));
```

## Deprecated patterns to flag

- `decodeScalar` / `decodeList` / `decodeInteger` / `decodeSorts`
- Direct reads from `location.query` for state that should be managed

## Exceptions — do NOT flag these

- Code in routing infrastructure itself (route definitions, redirects)
- One-off reads of `location.query` for analytics or logging (not state management)
- Legacy code not touched by the diff (only flag new/changed lines)
- Page filter params (`project`, `environment`, `statsPeriod`) managed by the global PageFilters system
