// Keep S.name() calls statically resolvable so Vite can omit unused catalog entries.
export * as S from "./catalog.ts";
export { each } from "./catalog.ts";
