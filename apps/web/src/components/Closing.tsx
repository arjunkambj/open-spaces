import { closing, download, links } from "../content";
import { version } from "../version";
import { DownloadButton } from "./DownloadButton";

export function Closing() {
  return (
    <section
      id="get"
      className="bg-violet relative mx-3 overflow-hidden rounded-[2.5rem] px-6 py-24 text-center sm:mx-6 sm:py-32"
    >
      <div className="bg-ink absolute -bottom-24 -left-16 hidden size-80 rounded-full lg:block dark:bg-[#2c2a26]" aria-hidden="true" />
      <div className="bg-lime-hot absolute -top-16 -right-14 h-36 w-40 -rotate-12 rounded-[2.5rem] lg:-top-12 lg:-right-10 lg:h-56 lg:w-64 lg:rounded-[3.5rem]" aria-hidden="true" />
      <div className="bg-sky-hot absolute right-[14%] bottom-12 hidden size-24 rounded-full lg:block" aria-hidden="true" />
      <div className="dots text-violet-hot/50 absolute top-20 left-[10%] h-32 w-48" aria-hidden="true" />

      <h2 className="display relative mx-auto max-w-[10ch] text-[clamp(3rem,8vw,7.5rem)] leading-[0.94]">
        {closing.title}
      </h2>
      <p className="text-muted relative mt-6 text-xl">{closing.lead}</p>
      <div className="relative mt-9 flex flex-wrap justify-center gap-3">
        <DownloadButton />
        <a href={links.repo} className="button-lime h-14 px-7 text-[17px]">
          {closing.codeButton}
        </a>
      </div>
      <p className="text-muted relative mt-5 text-sm">{`Version ${version} · ${download.requirements}`}</p>
      <p className="text-muted relative mx-auto mt-8 max-w-xl text-[15px] text-pretty">{closing.openSource}</p>
    </section>
  );
}
