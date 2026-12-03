import { agents, links } from "../content";
import { CopyButton } from "./CopyButton";

/** The deep panel: the part that happens in a terminal. */
export function Agents() {
  return (
    <section
      id="agents"
      className="bg-deep mx-3 my-6 rounded-[2.5rem] px-6 py-20 text-[#f3f0e9] sm:mx-6 sm:px-12 sm:py-28 lg:px-20"
    >
      <div className="mx-auto max-w-4xl text-center">
        <p className="tag bg-white/15 text-white">{agents.label}</p>
        <h2 className="display mt-5 text-[clamp(2.5rem,6vw,5.25rem)] leading-[1]">{agents.title}</h2>
        <p className="mx-auto mt-6 max-w-2xl text-lg text-pretty text-white/70">{agents.lead}</p>
      </div>

      <div className="mx-auto mt-14 max-w-4xl">
        <p className="label text-white/55">{agents.setupLabel}</p>
        <div className="mt-3 flex items-start justify-between gap-6 rounded-[1.4rem] bg-black/35 p-5 sm:p-6">
          <pre className="min-w-0 font-mono text-[13px] leading-6 break-words whitespace-pre-wrap sm:text-sm">
            <span className="text-lime-hot select-none" aria-hidden="true">
              ${" "}
            </span>
            <code>{agents.command}</code>
          </pre>
          <CopyButton text={agents.command} />
        </div>
        <p className="mt-3 text-sm text-pretty text-white/55">{agents.otherTools}</p>
      </div>

      <p className="label mt-16 text-white/55">{agents.examplesLabel}</p>
      <ul className="fills-hot mt-3 grid gap-4 md:grid-cols-3">
        {agents.examples.map((example) => (
          <li
            key={example.tool}
            className="text-ink flex min-h-64 flex-col justify-between gap-8 rounded-[1.75rem] p-7 sm:p-8"
          >
            <span className="display text-[2rem] leading-[1.1] text-pretty">“{example.ask}”</span>
            <code className="self-start rounded-full bg-white/60 px-3 py-1 font-mono text-[13px]">{example.tool}</code>
          </li>
        ))}
      </ul>

      <div className="mt-14 max-w-2xl text-[15px] text-pretty text-white/60">
        <p>{agents.limits}</p>
        <p className="mt-2">{agents.caution}</p>
        <p className="mt-5">
          <a
            href={links.agentGuide}
            className="font-medium text-white underline decoration-current/35 underline-offset-4 hover:decoration-current"
          >
            {agents.guideLink}
          </a>
        </p>
      </div>
    </section>
  );
}
