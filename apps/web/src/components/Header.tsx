import { header, links, nav } from "../content";
import { Brand } from "./Brand";
import { DownloadButton } from "./DownloadButton";

export function Header() {
  return (
    <header className="frame pt-3 sm:pt-4">
      <div className="bg-soft flex h-16 items-center justify-between gap-6 rounded-full pr-3 pl-5">
        <Brand />
        <nav aria-label="Main" className="hidden items-center gap-8 text-[15px] font-medium md:flex">
          {nav.map((item) => (
            <a key={item.href} href={item.href} className="text-muted hover:text-text transition-colors">
              {item.label}
            </a>
          ))}
        </nav>
        <div className="flex items-center gap-2">
          <a href={links.repo} className="button-lime hidden h-10 px-5 text-[15px] sm:inline-flex">
            {header.github}
          </a>
          <DownloadButton size="small" />
        </div>
      </div>
    </header>
  );
}
