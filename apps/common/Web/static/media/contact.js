(function () {

  let complete = false
  run()
  window.onload = run

  async function run() {
    const connURIel = document.getElementById("conn_req_uri_text");
    const mobileConnURIanchor = document.getElementById("mobile_conn_req_uri");
    const connQRCodes = document.getElementsByClassName("conn_req_uri_qrcode");
    console.log(connQRCodes);
    if (complete || !connURIel || !mobileConnURIanchor || connQRCodes < 2) return
    complete = true
    let connURI = document.location.toString()
    const parsedURI = new URL(connURI)
    const path = parsedURI.pathname.split("/")
    const len = path.length
    const action = path[len - (path[len - 1] == "" ? 2 : 1)]
    parsedURI.protocol = "https"
    parsedURI.pathname = "/" + action
    parsedURI.search = ""
    connURI = parsedURI.toString()
    console.log("connection URI: ", connURI)
    const hash = parsedURI.hash
    const hostname = parsedURI.hostname
    let appURI = "simplex:" + parsedURI.pathname
    appURI += action.length > 1 // not short link
              ? hash
              : !hash.includes("?") // otherwise add server hostname
              ? hash + "?h=" + hostname // no parameters
              : !hash.includes("?h=") && !hash.includes("&h=")
              ? hash + "&h=" + hostname // no "h" parameter
              : hash.replace(/([?&])h=([^&]+)/, `$1h=${hostname},$2`) // add as the first hostname to "h" parameter
    mobileConnURIanchor.href = appURI
    console.log("app URI: ", appURI)
    connURIel.innerText = "/c " + connURI
    if (["contact", "a", "c", "g", "r"].includes(action)) showReportLinks("/report?link=" + encodeURIComponent(connURI))
    for (const connQRCode of connQRCodes) {
      try {
        await QRCode.toCanvas(connQRCode, connURI, {
          errorCorrectionLevel: "M",
          color: {dark: "#062D56"}
        });
        connQRCode.style.width = "320px";
        connQRCode.style.height = "320px";
      } catch (err) {
        console.error(err);
      }
    }

    async function showReportLinks(reportURI) {
      const response = await fetch("/report", {method: "HEAD", cache: "no-store"}).catch(() => null)
      if (!response?.ok) return
      const warning = document.getElementById("report_warning")
      warning.addEventListener("close", () => {
        if (warning.returnValue === "continue") document.location.href = reportURI
      })
      for (const reportLink of document.querySelectorAll(".report_link")) {
        reportLink.hidden = false
        reportLink.addEventListener("click", (e) => {
          e.preventDefault()
          warning.returnValue = ""
          warning.showModal()
        })
      }
    }

    function contentCopyWithTooltip(parent) {
      const content = parent.querySelector(".content");
      const tooltip = parent.querySelector(".tooltiptext");
      console.log(parent.querySelector(".content_copy"), 111)
      console.log(parent)
      const copyButton = parent.querySelector(".content_copy");
      copyButton.addEventListener("click", copyAddress)
      copyButton.addEventListener("mouseout", resetTooltip)

      function copyAddress() {
        navigator.clipboard.writeText(content.innerText || content.value);
        tooltip.innerHTML = "Copied!";
      }

      function resetTooltip() {
        tooltip.innerHTML = "Copy to clipboard";
      }
    }

    function copyAddress() {
      navigator.clipboard.writeText(connURI);
      tooltipEl.innerHTML = "Copied!";
    }

    function resetTooltip() {
      tooltipEl.innerHTML = "Copy to clipboard";
    }
  }
})();
