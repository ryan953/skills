# React Testing Guidelines

**Prerequisite:** Only check this rule for test files (`*.spec.*`, `*.test.*`).

## Testing `useMatches()`

For components using `useMatches()`, pass `children` to instrument nested routes so `useMatches` returns the full route tree with handles:

```tsx
const routeChildren = [
  {
    path: 'one',
    handle: {name: 'One', path: '/one/'},
    children: [
      {
        path: 'two',
        handle: {name: 'Two', path: '/two/'},
        element: <div />,
        children: [
          {
            path: 'three',
            handle: {name: 'Three', path: '/three/'},
            element: <div />,
          },
        ],
      },
    ],
  },
];

render(
  <MyComponent />,
  {
    initialRouterConfig: {
      route: '/',
      location: {pathname: '/one/two/three/'},
      children: routeChildren,
    },
  }
);
```
