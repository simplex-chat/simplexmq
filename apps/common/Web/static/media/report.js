"use strict"

const splitLinks = (text) => [...new Set(text.split("\n").map((l) => l.trim()).filter(Boolean))]

const limitLinks = (field) => {
  const max = Number(field.dataset.maxLinks)
  const count = splitLinks(field.value).length
  const warning = document.getElementById("links-warning")
  warning.hidden = count <= max
  warning.textContent = count > max ? `Up to ${max} links can be sent at once, there are ${count}.` : ""
  field.form.querySelector("button[type=submit]").disabled = count > max
}

document.addEventListener("input", (e) => {
  if (e.target.id === "links") limitLinks(e.target)
})

document.addEventListener("submit", (e) => {
  if (!e.defaultPrevented) e.target.querySelector("button[type=submit]").disabled = true
})

window.addEventListener("pageshow", () => {
  const field = document.getElementById("links")
  if (field) limitLinks(field)
})
