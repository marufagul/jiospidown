# render.awk: expand one tarball script template (packaging/tarball/*.sh.in). Values come from
# the environment (render.sh exports a profile's .conf).
#   @@NAME@@                  replaced by $NAME (an unset NAME is an error)
#   #@if NAME / #@if !NAME    the lines up to the matching #@else or #@endif are kept only when
#   #@else / #@endif          $NAME is (or, with !, is not) "1"; may nest; the directive lines go
function die(msg) { print "render: " FILENAME ":" FNR ": " msg > "/dev/stderr"; failed = 1; exit 1 }
function val(n) { if (!(n in ENVIRON)) die("no value for " n); return ENVIRON[n] }
function flag(n,   neg, v) {
  neg = 0
  if (substr(n, 1, 1) == "!") { neg = 1; n = substr(n, 2) }
  v = (val(n) == "1")
  return neg ? !v : v
}
BEGIN { depth = 0; keep[0] = 1 }
/^[ \t]*#@if[ \t]/ { depth++; cond[depth] = flag($2); keep[depth] = keep[depth - 1] && cond[depth]; next }
/^[ \t]*#@else[ \t]*$/ { if (depth == 0) die("#@else without #@if"); keep[depth] = keep[depth - 1] && !cond[depth]; next }
/^[ \t]*#@endif[ \t]*$/ { if (depth == 0) die("#@endif without #@if"); depth--; next }
{
  if (!keep[depth]) next
  line = $0; out = ""
  while ((i = index(line, "@@")) > 0) {
    rest = substr(line, i + 2); j = index(rest, "@@")
    if (j == 0) break
    name = substr(rest, 1, j - 1)
    if (name !~ /^[A-Z_][A-Z0-9_]*$/) { out = out substr(line, 1, i + 1); line = rest; continue }
    out = out substr(line, 1, i - 1) val(name); line = substr(rest, j + 2)
  }
  print out line
}
END { if (!failed && depth != 0) die("missing #@endif") }
