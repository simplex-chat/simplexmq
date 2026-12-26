"use strict"

{
  const THEME_KEY = "theme"
  const DARK = "dark"
  const LIGHT = "light"
  const root = document.documentElement

  const readTheme = () => {
    try {
      return localStorage.getItem(THEME_KEY)
    } catch {
      return null
    }
  }

  const saveTheme = (theme) => {
    try {
      localStorage.setItem(THEME_KEY, theme)
    } catch {}
  }

  const stored = readTheme()
  if (stored === DARK || (stored === null && matchMedia("(prefers-color-scheme: dark)").matches)) root.classList.add(DARK)

  document.addEventListener("click", (e) => {
    if (e.target.closest(".theme-switch-btn")) saveTheme(root.classList.toggle(DARK) ? DARK : LIGHT)
  })
}
