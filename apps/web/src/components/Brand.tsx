import { site } from "../content";

/** The logo: the symbol (src/images/mark.png, made into brand.png at build time) and the name. */
export function Brand() {
  return (
    <a href="/" className="flex items-center gap-2" aria-label={site.name}>
      <img src="/brand.png" alt="" width={36} height={36} className="size-9" />
      <span className="font-serif text-[27px] leading-none font-semibold tracking-[-0.03em]">{site.wordmark}</span>
    </a>
  );
}
