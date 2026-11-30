-- Minimal stand-in for atelier.frame: floating-window border and title/footer.
local M = {}

M.border = "rounded"

function M.title(text) return { { " " .. text .. " ", "FloatTitle" } } end
function M.footer(text) return { { " " .. text .. " ", "FloatFooter" } } end

return M
