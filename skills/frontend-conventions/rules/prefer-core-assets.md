# Prefer core assets

Use `<Image>` from `@sentry/scraps/image` instead of intrinsic `<img>`.

```tsx
// bad
function Component() {
  return <img src="/path/to/image.jpg" />;
}

// good
import {Image} from '@sentry/scraps/image';
import image from 'sentry-images/example.jpg';

function Component() {
  return <Image src={image} alt="Descriptive Alt Attribute" />;
}
```
