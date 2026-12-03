import { Fragment } from "react";
import { shortcuts } from "../content";

export function Shortcuts() {
  return (
    <section id="dictation" className="frame py-24 sm:py-32">
      <p className="tag">{shortcuts.label}</p>
      <h2 className="giant">{shortcuts.title}</h2>
      <p className="text-muted mt-7 max-w-[46ch] text-xl text-pretty">{shortcuts.extras}</p>

      <dl className="mt-14 grid gap-4 sm:grid-cols-2 lg:grid-cols-6">
        {shortcuts.items.map((shortcut, index) => (
          <div
            key={shortcut.name}
            className={`flex min-h-56 flex-col justify-between gap-10 rounded-[1.75rem] p-7 ${
              index === 0 ? "bg-ink text-white sm:col-span-2 lg:col-span-3 dark:bg-[#2c2a26]" : "bg-soft"
            } ${index === 1 ? "lg:col-span-3" : index > 1 ? "lg:col-span-2" : ""}`}
          >
            <dt className="order-2">
              <span className="display block text-[2.1rem] leading-[1.05]">{shortcut.name}</span>
              <span className={`mt-2 block text-[17px] text-pretty ${index === 0 ? "text-white/75" : "text-muted"}`}>
                {shortcut.text}
              </span>
            </dt>
            <dd className="order-1 flex flex-wrap items-center gap-2">
              {shortcut.keys.map((key, keyIndex) => (
                <Fragment key={key}>
                  {keyIndex > 0 && (
                    <span className="font-semibold opacity-50" aria-hidden="true">
                      +
                    </span>
                  )}
                  <kbd className={index === 0 ? "key text-ink bg-white" : "key"}>{key}</kbd>
                </Fragment>
              ))}
            </dd>
          </div>
        ))}
      </dl>
      <p className="label mt-5">{shortcuts.lead}</p>
    </section>
  );
}
