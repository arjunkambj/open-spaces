import { Fragment } from "react";
import { download, hero, links } from "../content";
import { pictures } from "../pictures";
import { version } from "../version";
import { AppPicture } from "./AppPicture";
import { DownloadButton } from "./DownloadButton";
import { Pill } from "./Pill";

/**
 * The top of the page: the headline on the left; on the right, the app window among a few
 * playful shapes, with what you say and what lands on a card in front. The words on the card
 * arrive in turn; the timing is in global.css.
 */
export function Hero() {
  const typed = hero.typed.split(" ");
  return (
    <div className="overflow-x-clip">
      <section
        id="download"
        className="frame grid items-center gap-x-10 gap-y-14 pt-14 pb-20 sm:pt-20 lg:grid-cols-[minmax(0,32rem)_1fr] lg:pb-28"
      >
        <div>
          <p className="bg-violet inline-flex items-center gap-2.5 rounded-full py-1.5 pr-4 pl-1.5 text-[15px] font-medium">
            <span className="bg-ink rounded-full px-2.5 py-0.5 text-[13px] font-semibold text-white">
              {hero.badgeTag}
            </span>
            {hero.badge}
          </p>
          <h1 className="display isolate mt-7 text-[clamp(3.25rem,8vw,6.75rem)] leading-[0.93]">
            {hero.headlineStart}{" "}
            <span className="squiggle">
              {hero.headlineMark}
              <svg viewBox="0 0 200 20" preserveAspectRatio="none" aria-hidden="true">
                <path
                  d="M3 12 C 25 2, 45 18, 68 10 S 110 2, 135 11 S 180 16, 197 6"
                  fill="none"
                  stroke="currentColor"
                  strokeWidth="7"
                  strokeLinecap="round"
                />
              </svg>
            </span>
          </h1>
          <p className="mt-8 max-w-[30ch] text-xl text-pretty sm:text-[22px] sm:leading-[1.45]">{hero.lead}</p>
          <div className="mt-9">
            <DownloadButton />
          </div>
          <p className="text-muted mt-5 text-sm">{`Version ${version} · ${download.requirements}`}</p>
          <p className="text-muted mt-1 max-w-md text-sm text-pretty">
            {download.firstLaunch}{" "}
            <a href={links.install} className="link">
              {download.firstLaunchLink}
            </a>
          </p>
        </div>

        <figure className="relative pt-16 pb-40 pl-[10%] sm:pb-32">
          <div className="bg-lime absolute top-0 -right-[30%] bottom-16 left-0 rounded-[46%_54%_38%_62%/52%_40%_60%_48%]" />
          <div className="dots text-violet-hot/60 absolute top-2 left-0 h-32 w-48" />
          <div className="bg-sun absolute bottom-6 left-[2%] size-40 rounded-full sm:size-52" />
          <div className="bg-violet-hot absolute right-[4%] bottom-4 size-28 rotate-12 rounded-[2rem] sm:size-36" />
          <div className="window relative lg:w-[125%]">
            <AppPicture
              picture={pictures.home}
              alt={hero.pictureAlt}
              sizes="(min-width: 1024px) 900px, calc(100vw - 48px)"
              first
            />
          </div>
          <p className="bg-lime-hot text-ink absolute top-4 right-[6%] rotate-6 rounded-full px-5 py-2.5 font-semibold">
            {hero.sticker}
          </p>
          <div className="bg-paper absolute bottom-0 left-0 w-[min(28rem,94%)] -rotate-2 rounded-[1.6rem] p-5 outline-6 outline-lime sm:p-6">
            <p className="label">{hero.saidLabel}</p>
            <div className="mt-2.5 flex items-center gap-3">
              <Pill label={hero.pillLabel} />
              <p className="said text-muted font-mono text-[13px] sm:text-sm">
                {hero.said.map((word, index) => (
                  <Fragment key={index}>
                    {index > 0 && " "}
                    <span className={"filler" in word ? "word filler" : "word"}>{word.text}</span>
                  </Fragment>
                ))}
              </p>
            </div>
            <p className="label mt-4">{hero.typedLabel}</p>
            <p className="typed display mt-1.5 text-[clamp(1.5rem,2.6vw,1.95rem)] leading-[1.1]">
              {typed.map((word, index) => (
                <Fragment key={index}>
                  {index > 0 && " "}
                  <span className="word inline-block">{word}</span>
                </Fragment>
              ))}
              <span className="caret" aria-hidden="true" />
            </p>
          </div>
        </figure>
      </section>
    </div>
  );
}
