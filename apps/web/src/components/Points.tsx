import type { ReactNode } from "react";
import { points } from "../content";

const icons: ReactNode[] = [
  <path key="app" d="M7 11h34v22H7zM17 39h14M24 33v6" />,
  <path key="lock" d="M11 21h26v19H11zM16 21v-5a8 8 0 0 1 16 0v5" />,
  <path key="code" d="m17 16-9 8 9 8M31 16l9 8-9 8M27 12l-6 24" />,
];

/** Three short reasons, each on its own colour. */
export function Points() {
  return (
    <ul className="frame fills grid gap-4 md:grid-cols-3">
      {points.map((point, index) => (
        <li key={point.title} className="rounded-[1.75rem] p-7 text-[17px] text-pretty sm:text-lg">
          <span className="bg-paper mb-6 grid size-14 place-items-center rounded-2xl" aria-hidden="true">
            <svg
              width="28"
              height="28"
              viewBox="0 0 48 48"
              fill="none"
              stroke="currentColor"
              strokeWidth="2.8"
              strokeLinecap="round"
              strokeLinejoin="round"
            >
              {icons[index]}
            </svg>
          </span>
          <strong className="display mb-2 block text-[1.85rem] leading-[1.1] font-[500]">{point.title}</strong>
          {point.text}
        </li>
      ))}
    </ul>
  );
}
