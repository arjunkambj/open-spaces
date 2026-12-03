import { footer, site } from "../content";

export function Footer() {
  return (
    <footer className="frame pt-20">
      <div className="grid gap-10 md:grid-cols-[2fr_1fr_1fr_1fr]">
        <div className="text-muted max-w-sm text-[15px] text-pretty">
          <p>{footer.independent}</p>
          <p className="mt-1">{footer.pictures}</p>
        </div>
        {footer.columns.map((column) => (
          <div key={column.title}>
            <h2 className="text-[15px] font-semibold">{column.title}</h2>
            <ul className="mt-3 space-y-2 text-[15px]">
              {column.links.map((link) => (
                <li key={link.href}>
                  <a href={link.href} className="text-muted hover:text-text transition-colors">
                    {link.label}
                  </a>
                </li>
              ))}
            </ul>
          </div>
        ))}
      </div>
      <div className="mt-16 flex items-center gap-[3vw] pb-10" aria-hidden="true">
        <img src="/mark.png" alt="" width={230} height={230} loading="lazy" className="w-[16vw] max-w-[230px]" />
        <span className="font-serif text-[clamp(5rem,23vw,21rem)] leading-[0.8] font-semibold tracking-[-0.05em]">
          {site.wordmark}
          <span className="text-lime-hot">.</span>
        </span>
      </div>
    </footer>
  );
}
