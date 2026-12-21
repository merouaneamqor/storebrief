module StoreAccessHelper
  # Inline SVG QR code for a join link; the URL is the only input.
  def store_access_qr(url)
    RQRCode::QRCode.new(url).as_svg(module_size: 5, standalone: true, use_path: true, viewbox: true,
                                    svg_attributes: { class: "store-access__qr", role: "img",
                                                      "aria-label": t("store_access.links.qr_label") }).html_safe
  end
end
