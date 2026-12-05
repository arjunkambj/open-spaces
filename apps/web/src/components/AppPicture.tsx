import { type Picture, pictureFormats, pictureUrl, widthsOf } from "../pictures";

/**
 * A picture of the app, in the sizes and formats a browser can choose from. The width and
 * height are set, so the page does not jump while it loads.
 */
export function AppPicture({
  picture,
  alt,
  sizes,
  first = false,
}: {
  picture: Picture;
  alt: string;
  /** How wide the picture is shown, as the browser's `sizes` rule. */
  sizes: string;
  /** For the picture at the top of the page: load it at once. */
  first?: boolean;
}) {
  const widths = widthsOf(picture);
  const srcSet = (format: (typeof pictureFormats)[number]) =>
    widths.map((width) => `${pictureUrl(picture, width, format)} ${width}w`).join(", ");

  return (
    <picture>
      {pictureFormats.map((format) => (
        <source key={format} type={`image/${format}`} srcSet={srcSet(format)} sizes={sizes} />
      ))}
      <img
        src={pictureUrl(picture, Math.min(1280, picture.width), "webp")}
        width={picture.width}
        height={picture.height}
        alt={alt}
        loading={first ? "eager" : "lazy"}
        fetchPriority={first ? "high" : "auto"}
        decoding="async"
        className="block h-auto w-full"
      />
    </picture>
  );
}
