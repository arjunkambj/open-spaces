import { meetings } from "../content";
import { pictures } from "../pictures";
import { AppPicture } from "./AppPicture";

export function Meetings() {
  return (
    <section
      id="meetings"
      className="bg-lime mx-3 grid gap-12 overflow-hidden rounded-[2.5rem] pt-16 pl-6 sm:mx-6 sm:pl-12 lg:grid-cols-[minmax(0,32rem)_1fr] lg:pt-24 lg:pl-20"
    >
      <div className="pr-6 lg:pb-24">
        <p className="tag bg-paper">{meetings.label}</p>
        <h2 className="giant text-[clamp(3rem,7vw,6.5rem)]">{meetings.title}</h2>
        {meetings.text.map((paragraph) => (
          <p key={paragraph} className="mt-6 text-lg text-pretty sm:text-xl">
            {paragraph}
          </p>
        ))}
        <p className="bg-paper mt-7 rounded-2xl px-5 py-4 text-[15px] text-pretty">{meetings.crash}</p>
      </div>
      <div className="window max-h-[40rem] self-end rounded-none rounded-tl-3xl">
        <AppPicture
          picture={pictures.meeting}
          alt={meetings.pictureAlt}
          sizes="(min-width: 1216px) 680px, (min-width: 1024px) 55vw, calc(100vw - 48px)"
        />
      </div>
    </section>
  );
}
