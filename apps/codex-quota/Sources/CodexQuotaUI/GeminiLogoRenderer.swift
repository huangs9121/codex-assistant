import AppKit

public enum GeminiLogoRenderer {
    // Four-point sparkle silhouette representing Gemini, rendered as a monochrome menu bar template.
    private static let geminiSVG = """
    <svg role="img" viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg"><title>Gemini</title><path d="M12 1.25c.38 5.2 2.9 7.82 8.2 8.75.4.07.83.12 1.28.15.36.02.36.56 0 .58-5.5.42-8.28 3.06-9.12 8.46-.07.42-.11.85-.14 1.3-.02.35-.44.35-.46 0-.38-5.2-2.9-7.82-8.2-8.75a16 16 0 0 1-1.28-.15c-.36-.02-.36-.56 0-.58 5.5-.42 8.28-3.06 9.12-8.46.07-.42.11-.85.14-1.3.02-.35.44-.35.46 0Z" fill="black"/></svg>
    """

    public static func image(size: CGFloat = 17) -> NSImage {
        let source = NSImage(data: Data(geminiSVG.utf8))!
        let inset: CGFloat = size >= 16 ? 1 : 0.5
        let renderedSize = size - inset * 2
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            source.draw(
                in: NSRect(x: inset, y: inset, width: renderedSize, height: renderedSize),
                from: .zero,
                operation: .sourceOver,
                fraction: 1
            )
            return true
        }
        image.isTemplate = true
        return image
    }
}
