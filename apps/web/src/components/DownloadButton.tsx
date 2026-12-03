import { download, links } from "../content";

export function DownloadButton({ size = "large" }: { size?: "small" | "large" }) {
  if (size === "small") {
    return (
      <a href={links.download} className="button h-10 px-5 text-[15px]">
        {download.shortButton}
      </a>
    );
  }
  return (
    <a href={links.download} className="button h-14 px-7 text-[17px]">
      {download.button}
      <svg
        viewBox="0 0 20 20"
        width="18"
        height="18"
        fill="none"
        stroke="currentColor"
        strokeWidth="2"
        strokeLinecap="round"
        strokeLinejoin="round"
        aria-hidden="true"
      >
        <path d="M10 3.5v12m0 0 4.5-4.5M10 15.5 5.5 11" />
      </svg>
    </a>
  );
}
