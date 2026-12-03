import { privacy } from "../content";

export function Privacy() {
  return (
    <section id="privacy" className="frame py-24 sm:py-32">
      <p className="tag">{privacy.label}</p>
      <h2 className="giant">{privacy.title}</h2>
      <p className="text-muted mt-7 max-w-2xl text-xl text-pretty">{privacy.lead}</p>

      <div className="fills mt-14 grid gap-4 md:grid-cols-2 lg:grid-cols-4">
        {privacy.columns.map((column) => (
          <div key={column.title} className="rounded-[1.75rem] p-7 sm:p-8">
            <h3 className="display text-[2rem] leading-[1.1]">{column.title}</h3>
            <ul className="mt-5 space-y-3 text-[17px] text-pretty">
              {column.items.map((item) => (
                <li key={item} className="flex gap-3">
                  <span className="bg-text mt-[0.6em] size-2 shrink-0 rounded-full" aria-hidden="true" />
                  <span>{item}</span>
                </li>
              ))}
            </ul>
          </div>
        ))}
      </div>
      <p className="text-muted mt-10 max-w-3xl text-sm text-pretty">{privacy.note}</p>
      <p className="text-muted mt-1 text-sm">{privacy.thisPage}</p>
    </section>
  );
}
