import test from "node:test"
import assert from "node:assert/strict"
import { parseLink, choose } from "./open-in-nvim.mjs"

const pane = (pane_id, tab_id, label, cwd) => ({ pane_id, tab_id, workspace_id: "w", label, cwd })

test("a project-relative link keeps its path and root", () => {
  const { ref, root, from } = parseLink("nvimopen://open?path=src/A.php&line=155&col=1&pane=w%3Ap4&root=/p/vendor")
  assert.deepEqual(ref, { path: "src/A.php", line: 155, column: 1 })
  assert.equal(root, "/p/vendor")
  assert.equal(from, "w:p4")
})

test("a relative link without a project directory is refused", () => {
  assert.throws(() => parseLink("nvimopen://open?path=src/A.php"), /project directory/)
})

test("the Neovim pane of Claude's own tab wins, even when another project contains the file", () => {
  const panes = [pane("p4", "t1", "claude", "/p/vendor"), pane("p1", "t1", "nvim", "/p"), pane("p9", "t2", null, "/p/vendor/pkg")]
  const nvims = [{ pane: panes[1] }, { pane: panes[2] }]
  assert.equal(choose({ nvims, panes }, "/p/vendor/pkg/a.php", "p4").pane.pane_id, "p1")
})

test("several Neovims in the tab: the one labelled nvim", () => {
  const panes = [pane("p4", "t1", "claude", "/p"), pane("p1", "t1", null, "/p"), pane("p2", "t1", "nvim", "/q")]
  const nvims = [{ pane: panes[1] }, { pane: panes[2] }]
  assert.equal(choose({ nvims, panes }, "/p/a.php", "p4").pane.pane_id, "p2")
})

test("no Neovim in the tab: the one whose directory contains the file", () => {
  const panes = [pane("p4", "t1", "claude", "/p"), pane("p1", "t2", null, "/q"), pane("p2", "t3", null, "/p/x")]
  const nvims = [{ pane: panes[1] }, { pane: panes[2] }]
  assert.equal(choose({ nvims, panes }, "/p/x/a.php", "p4").pane.pane_id, "p2")
})
