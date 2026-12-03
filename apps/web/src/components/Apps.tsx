import { apps } from "../content";

/** The apps from the sample picture, as coloured chips. */
export function Apps() {
  return (
    <section className="frame pt-24 text-center sm:pt-28">
      <h2 className="display text-[clamp(2rem,3.6vw,2.75rem)]">{apps.title}</h2>
      <ul className="fills mt-8 flex flex-wrap justify-center gap-3">
        {apps.names.map((name) => (
          <li key={name} className="rounded-full px-6 py-3 text-lg font-semibold sm:text-xl">
            {name}
          </li>
        ))}
      </ul>
    </section>
  );
}
