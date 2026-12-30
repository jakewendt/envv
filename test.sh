#!/bin/sh
#
# test.sh - test suite for envv
#
# Usage:  sh test.sh [path-to-envv]        (or just "make test")
#         VERBOSE=1 sh test.sh             list passing tests too
#
# Plain POSIX sh; no test framework needed.  Exits 0 if every assertion
# passes and 1 otherwise.

ENVV=${1:-./envv}
case $ENVV in
   /*) ;;
   *) ENVV=`pwd`/$ENVV ;;
esac
if [ ! -x "$ENVV" ]; then
   echo "test.sh: $ENVV not found or not executable (run make first)" >&2
   exit 1
fi
export ENVV

# Release number according to each file that states it
SRC=`dirname "$0"`
V_MAKE=`sed -n 's/^VERSION=//p' "$SRC/Makefile"`
V_README=`sed -n 's/^\* Version \([0-9.]*\).*/\1/p' "$SRC/README" | head -n 1`
V_MAN=`sed -n 's/^\.TH .*"envv \([0-9.]*\)".*/\1/p' "$SRC/envv.1"`

TMP=`mktemp -d "${TMPDIR:-/tmp}/envv-test.XXXXXX"` || exit 1
trap 'rm -rf "$TMP"' 0
trap 'exit 1' 1 2 15
cd "$TMP" || exit 1

# envv deliberately never frees what it hands to putenv()
ASAN_OPTIONS=detect_leaks=0; export ASAN_OPTIONS
LC_ALL=C; export LC_ALL

PASS=0; FAIL=0; SKIP=0
NL='
'

#----------------------------------------------------------------------
# Harness
#----------------------------------------------------------------------

section() { [ -z "$VERBOSE" ] || printf '\n== %s\n' "$1"; }
pass()    { PASS=$((PASS+1)); [ -z "$VERBOSE" ] || printf 'ok    %s\n' "$1"; }
fail()    { FAIL=$((FAIL+1)); printf 'FAIL  %s\n' "$1"; }
skip()    { SKIP=$((SKIP+1)); printf 'skip  %s\n' "$1"; }

# assert_eq DESC EXPECTED ACTUAL
assert_eq() {
   if [ "$2" = "$3" ]; then
      pass "$1"
   else
      fail "$1"
      printf '        expected: [%s]\n        actual:   [%s]\n' "$2" "$3"
   fi
}

# run SHELL P ARGS... - run envv with $SHELL and $P set as given ("-"
# means unset).  Stdin comes from the file ./in.  Sets:
#   OUT  stdout, exactly, less one final newline
#   ERR  stderr
#   RC   exit status
# The CPU limit turns an infinite loop into a non-zero RC.
run() {
   _shell=$1; _p=$2; shift 2
   {
      (
	 ulimit -c 0; ulimit -t 2
	 if [ "$_shell" = - ]; then unset SHELL; else SHELL=$_shell; export SHELL; fi
	 if [ "$_p" = - ]; then unset P; else P=$_p; export P; fi
	 exec "$ENVV" "$@" <in >out 2>err
      )
      RC=$?
   } 2>/dev/null
   OUT=`cat out; echo .`; OUT=${OUT%.}; OUT=${OUT%"$NL"}
   ERR=`cat err`
}

# result - everything about the last run, as a single string
result() {
   printf '%s' "$OUT"
   [ -z "$ERR" ] || printf ' <stderr: %s>' "$ERR"
   [ "$RC" -eq 0 ] || printf ' <exit %s>' "$RC"
}

# t DESC SHELL P EXPECTED ARGS... - directive on the command line.
# Requires exact stdout, nothing on stderr, and exit status 0.
t() {
   _desc=$1; _sh=$2; _path=$3; _want=$4; shift 4
   : >in
   run "$_sh" "$_path" "$@"
   assert_eq "$_desc" "$_want" "`result`"
}

# s DESC SHELL P EXPECTED STDIN-FORMAT [OPTS...] - directives on stdin.
# STDIN-FORMAT goes through printf, so write \\ for one backslash.
s() {
   _desc=$1; _sh=$2; _path=$3; _want=$4
   printf "$5" >in
   shift 5
   run "$_sh" "$_path" "$@"
   assert_eq "$_desc" "$_want" "`result`"
}

# assert_err DESC EXIT-STATUS TEXT - check the last run's failure
assert_err() {
   case $ERR in
      *"$3"*) assert_eq "$1" "$2" "$RC" ;;
      *) assert_eq "$1" "stderr containing '$3'" "$ERR" ;;
   esac
}

# repeat STRING COUNT
repeat() { awk -v s="$1" -v n="$2" 'BEGIN { while (n-- > 0) printf "%s", s }'; }

#----------------------------------------------------------------------
section "shell detection"
#----------------------------------------------------------------------
for x in ash bash dash ksh mksh rsh sh zsh; do
   t "$x is sh-like" "/bin/$x" - "V=1; export V" set V 1
done
for x in csh tcsh; do
   t "$x is csh-like" "/bin/$x" - "setenv V 1" set V 1
done
t "SHELL without a directory"   tcsh                - "setenv V 1"      set V 1
t "SHELL in a deep directory"   /opt/tcsh/bin/bash  - "V=1; export V"   set V 1

# Otherwise the passwd entry decides, which depends on who runs the tests
for x in /usr/bin/fish /bin/sh/ "" -; do
   : >in; run "$x" - set V 1
   case "`result`" in
      "V=1; export V"|"setenv V 1") pass "SHELL='$x' falls back to passwd" ;;
      *"Can't figure out shell type!"*"<exit 1>") pass "SHELL='$x': no usable shell" ;;
      *) fail "SHELL='$x' falls back to passwd: `result`" ;;
   esac
done

#----------------------------------------------------------------------
section "set and local"
#----------------------------------------------------------------------
t "set (sh)"            sh  - "NAME=David; export NAME"   set NAME David
t "set (csh)"           csh - "setenv NAME David"         set NAME David
t "local (sh)"          sh  - "name=David"                local name David
t "local (csh)"         csh - "set name=David"            local name David
t "set empty (sh)"      sh  - "V=; export V"              set V ""
t "set empty (csh)"     csh - "setenv V "                 set V ""
t "set value with a leading dash"  sh - "V=-x; export V"  set V -x
t "set ignores extra arguments"    sh - "V=1; export V"   set V 1 2 3
t "directives ignore case: SET"    sh - "V=1; export V"   SET V 1
t "directives ignore case: LoCaL"  sh - "V=1"             LoCaL V 1

#----------------------------------------------------------------------
section "escaping"
#----------------------------------------------------------------------
t "man page example (csh)" csh - 'setenv NAME David\*\ F.\ Skoll' set NAME 'David* F. Skoll'
t "man page example, -e"   csh - 'setenv NAME David* F. Skoll'    -e set NAME 'David* F. Skoll'
for c in '\' '"' "'" '!' '$' '%' '^' '&' '*' '(' ')' '[' ']' '<' '>' \
	 '{' '}' '`' '~' '|' ' ' ';' '?' '	' '#'; do
   t "escapes [$c]"       sh - "V=a\\${c}b; export V" set V "a${c}b"
   t "-e leaves [$c]"     sh - "V=a${c}b; export V"   -e set V "a${c}b"
done
for c in / . , : + - _ = @; do
   t "does not escape [$c]" sh - "V=a${c}b; export V" set V "a${c}b"
done
t "quotes a newline (sh)"   sh  - "V=a'${NL}'b; export V"   set V "a${NL}b"
t "quotes a newline (csh)"  csh - "setenv V a'\\${NL}'b"     set V "a${NL}b"
t "-e leaves a newline"     sh  - "V=a${NL}b; export V"     -e set V "a${NL}b"
t "escapes path components" sh '/my dir:/b' 'P=/my\ dir:/b:/c\$d; export P' add P '/c$d'
t "escapes choose"          sh - 'a\ b' choose 'a b' c

#----------------------------------------------------------------------
section "add"
#----------------------------------------------------------------------
B=/bin:/usr/bin
t "add at end (sh)"         sh  $B "P=/bin:/usr/bin:/foo; export P"  add P /foo
t "add at end (csh)"        csh $B "setenv P /bin:/usr/bin:/foo"     add P /foo
t "add at 1"                csh $B "setenv P /foo:/bin:/usr/bin"     add P /foo 1
t "add at 2"                csh $B "setenv P /bin:/foo:/usr/bin"     add P /foo 2
t "add past the end"        csh $B "setenv P /bin:/usr/bin:/foo"     add P /foo 3
t "add at 999"              csh $B "setenv P /bin:/usr/bin:/foo"     add P /foo 999
t "add at 0"                csh $B "setenv P /bin:/usr/bin:/foo"     add P /foo 0
t "add at -1"               csh $B "setenv P /bin:/usr/bin:/foo"     add P /foo -1
t "add at non-number"       csh $B "setenv P /bin:/usr/bin:/foo"     add P /foo xyz
t "add when present: silent"            csh $B ""                          add P /bin
t "add present + position is a move"    csh $B "setenv P /usr/bin:/bin"    add P /bin 2
t "add to unset (sh)"       sh  -  "P=/foo; export P"                add P /foo
t "add to unset (csh)"      csh -  "setenv P /foo"                   add P /foo
t "add to unset, at 1"      sh  -  "P=/foo; export P"                add P /foo 1
t "add to empty"            sh  "" "P=/foo; export P"                add P /foo
t "add: prefix is not a match"          sh /usr/foo   "P=/usr/foo:/usr; export P"    add P /usr
t "add: longer name is not a match"     sh /usr       "P=/usr:/usr/foo; export P"    add P /usr/foo
t "add: 1.6 fix, /u/share vs /usr/foo"  sh /usr/foo   "P=/usr/foo:/u/share; export P" add P /u/share
t "add is case-sensitive"               sh /Foo       "P=/Foo:/foo; export P"        add P /foo
t "add drops leading and doubled colons" sh ::/a::/b  "P=/a:/b:/c; export P"         add P /c
t "add drops a trailing colon"          sh /a:/b:     "P=/a:/b:/c; export P"         add P /c
t "add drops several trailing colons"   sh /a:::      "P=/a:/c; export P"            add P /c
t "add to nothing but colons"           sh :::        "P=/c; export P"               add P /c

#----------------------------------------------------------------------
section "del"
#----------------------------------------------------------------------
M=/man:/usr/man
t "del first"               bash $M "P=/usr/man; export P"  del P /man
t "del last"                bash $M "P=/man; export P"      del P /usr/man
t "del absent: silent"      bash $M ""                      del P /foo
t "del middle"              csh  a:b:c "setenv P a:c"       del P b
t "del from unset: silent"  bash -  ""                      del P /foo
t "del from empty: silent"  bash "" ""                      del P /foo
t "del only component (sh)"  sh  /a "P=; export P"          del P /a
t "del only component (csh)" csh /a "setenv P "             del P /a
t "del removes only the first duplicate" sh a:b:a "P=b:a; export P" del P a
t "del ignores a position"  sh   a:b:c "P=a:c; export P"    del P b 1

#----------------------------------------------------------------------
section "move"
#----------------------------------------------------------------------
D=a:b:c:d
t "move forward"            tcsh $D "setenv P b:a:c:d"      move P a 2
t "move past the end"       tcsh $D "setenv P b:c:d:a"      move P a 999
t "move last to first"      tcsh $D "setenv P d:a:b:c"      move P d 1
t "move absent: silent"     tcsh $D ""                      move P e 1
t "move first to last"      sh   $D "P=b:c:d:a; export P"   move P a 4
t "move back one"           sh   $D "P=a:c:b:d; export P"   move P c 2
t "move to where it is"     sh   $D "P=a:b:c:d; export P"   move P b 2
t "move to -1 goes last"    sh   $D "P=a:c:d:b; export P"   move P b -1
t "move in unset: silent"   sh   -  ""                      move P a 1
: >in; run sh $D move P a
assert_eq "move without a position prints no command" "" "$OUT"
assert_err "move without a position complains" 0 "position must be supplied for 'move'"

#----------------------------------------------------------------------
section "trailing slashes"
#----------------------------------------------------------------------
t "/a/ matches /a (del)"    sh /a:/b   "P=/b; export P"      del P /a/
t "/a matches /a/ (del)"    sh /a/:/b  "P=/b; export P"      del P /a
t "/a/// matches /a (del)"  sh /a:/b   "P=/b; export P"      del P /a///
t "add takes the new slash in place"    sh /a:/b   "P=/a/:/b; export P" add P /a/
t "add drops the old slash in place"    sh /a/:/b  "P=/a:/b; export P"  add P /a
t "move takes the new slash"            sh /a:/b   "P=/b:/a/; export P" move P /a/ 2
t "slashes: /usr/ is not /usr/bin"      sh /usr/bin "" del P /usr/

#----------------------------------------------------------------------
section "choose"
#----------------------------------------------------------------------
t "choose (sh)"             bash - script.sh  choose script.sh script.csh
t "choose (csh)"            tcsh - script.csh choose script.sh script.csh

#----------------------------------------------------------------------
section "options and errors"
#----------------------------------------------------------------------
t "-s set (sh)"             sh  - "V=1; export V ;"        -s set V 1
t "-s set (csh)"            csh - "setenv V 1 ;"           -s set V 1
t "-s local (sh)"           sh  - "V=1 ;"                  -s local V 1
t "-s add (sh)"             sh  /a "P=/a:/b; export P ;"   -s add P /b
t "-s add (csh)"            csh /a "setenv P /a:/b ;"      -s add P /b
t "-s choose"               sh  - "a ;"                    -s choose a b
t "options combine: -es"    sh  - "V=a b; export V ;"      -es set V "a b"
t "options separately"      sh  - "V=a b; export V ;"      -s -e set V "a b"
t "upper-case options"      sh  - "V=a b; export V ;"      -ES set V "a b"

: >in
run sh - -h;           assert_err "-h prints usage"             1 "Usage:"
case $ERR in
   *"(version $V_MAKE)"*) pass "envv reports the version in the Makefile" ;;
   *) fail "envv does not report the version in the Makefile ($V_MAKE)" ;;
esac
assert_eq "README and Makefile versions agree"   "$V_MAKE" "$V_README"
assert_eq "man page and Makefile versions agree" "$V_MAKE" "$V_MAN"
run sh - set;          assert_err "one argument: usage"         1 "Usage:"
run sh - set V;        assert_err "two arguments: usage"        1 "Usage:"
run sh - frob V 1;     assert_err "unknown directive: usage"    1 "Usage:"
assert_eq "errors print nothing on stdout" "" "$OUT"
run sh - -x set V 1;   assert_err "unknown option warns"        0 "Unknown option 'x'"
assert_eq "unknown option is otherwise ignored" "V=1; export V" "$OUT"

#----------------------------------------------------------------------
section "long input (command line)"
#----------------------------------------------------------------------
X=`repeat x 5000`
t "5000-character value (issue #7)"  sh - "V=$X; export V" set V "$X"
t "5000-character directory"         sh /a "P=/a:/$X; export P" add P "/$X"
X=`repeat v 1000`
t "1000-character variable name"     sh - "$X=1; export $X" set "$X" 1
X=`awk 'BEGIN { for (i=1; i<=300; i++) printf "%s/d%d", (i>1 ? ":" : ""), i }'`
t "300 components survive an add"    sh "$X" "P=$X:/new; export P" add P /new
t "component 290 of 300 is found (add)" sh "$X" ""       add P /d290
t "component 290 of 300 is found (del)" sh "$X" \
   "P=`printf '%s' "$X" | sed 's,:/d290:,:,'`; export P" del P /d290
X=`repeat /component 1000`
t "10000-character path survives"    sh "$X" "P=$X:/new; export P" add P /new

#----------------------------------------------------------------------
section "directives on stdin"
#----------------------------------------------------------------------
# Issue #5: getchar() was stored in a char.  Where char is unsigned (most
# non-Apple ARM, RISC-V, POWER) EOF was never seen and envv looped forever.
# Where char is signed, a 0xFF byte was mistaken for EOF.
: >in; run sh -
assert_eq "EOF on empty stdin ends the program (issue #5)" "" "`result`"
if [ "$RC" -ne 0 ]; then
   skip "all other stdin tests, because envv does not stop at EOF"
else
   s "EOF after a command"           sh - "V=1; export V"      'set V 1\n'
   s "last line needs no newline"    sh - "A=1; export A${NL}B=2; export B" 'set A 1\nset B 2'
   s "last line needs no newline, with a position" sh /a "P=/b:/a; export P" 'add P /b 1'
   s "last line may end in blanks"   sh - "V=1; export V"      'set V 1  '
   s "last line of blanks only"      sh - "V=1; export V"      'set V 1\n  '
   s "EOF in a directive"            sh - " <stderr: $ENVV: not enough arguments in command>" 'set'
   s "EOF in a variable name"        sh - " <stderr: $ENVV: not enough arguments in command>" 'set V'
   s "EOF after a backslash"         sh - "V=1; export V"      'set V 1\\'
   s "EOF after only a backslash"    sh - "V=1; export V"      'set V 1\n\\'
   s "EOF in a skipped long word"    sh - "V=1; export V <stderr: $ENVV: not enough arguments in command>" "set V 1\\n`repeat d 60`"
   s "byte 0xFF is not EOF (issue #5)" sh - \
      "`printf 'A=x\377y; export A\nB=2; export B'`"           'set A x\377y\nset B 2\n'
   s "0xFF first in a line is not EOF" sh - \
      "B=2; export B <stderr: `printf '%s: unknown directive \377' "$ENVV"`>" '\377 a b\nset B 2\n'
   s "UTF-8 passes through"          sh - "`printf 'A=caf\303\251; export A'`" 'set A caf\303\251\n'

   s "several commands (sh)"  sh - "A=1; export A${NL}B=2; export B${NL}c=3" \
      'set A 1\nset B 2\nlocal c 3\n'
   s "several commands (csh)" csh /x "setenv A 1${NL}set c=3${NL}setenv P /x:/bin/foo${NL}no" \
      'set A 1\nlocal c 3\nadd P /bin/foo\nchoose yes no\n'
   s "-s applies to each"     sh - "A=1; export A ;${NL}B=2; export B ;" 'set A 1\nset B 2\n' -s
   s "-e applies"             sh - 'A=a b; export A'          'set A a\\ b\n' -e
   s "blank lines, indentation, tabs, trailing blanks" sh - "A=1; export A${NL}B=2; export B" \
      '\n\n  set A 1\n\n\tset\tB   2  \n\n'
   s "CRLF line ends"         sh - "A=1; export A${NL}B=2; export B" 'set A 1\r\nset B 2\r\n'

   s "escaped space"          sh - 'N=David\ Skoll; export N' 'set N David\\ Skoll\n'
   s "escaped backslash"      sh - 'N=a\\b; export N'         'set N a\\\\b\n'
   s "needless escape"        sh - 'N=abc; export N'          'set N a\\bc\n'
   s "specials need no escape on input" sh - 'N=\$x\*; export N' 'set N $x*\n'

   s "adds accumulate"        sh /a "P=/a:/b; export P${NL}P=/a:/b:/c; export P" 'add P /b\nadd P /c\n'
   s "adds accumulate from unset" sh - "P=/b; export P${NL}P=/c:/b; export P" 'add P /b\nadd P /c 1\n'
   s "add then del"           sh /a "P=/a:/b; export P${NL}P=/b; export P"  'add P /b\ndel P /a\n'
   s "add then move"          sh /a "P=/a:/b; export P${NL}P=/b:/a; export P" 'add P /b\nmove P /b 1\n'
   s "move then move"         sh a:b:c "P=b:c:a; export P${NL}P=c:b:a; export P" 'move P a 3\nmove P b 2\n'
   s "add already added: silent" sh - "P=/b; export P"        'add P /b\nadd P /b\n'
   s "del of the only component, then add" sh /a "P=; export P${NL}P=/b; export P" \
      'del P /a\nadd P /b\n'
   # This once read past the end of Q into what was left of P
   s "trailing colon, after a longer path" sh 0123456789012345:/STALE \
      "P=0123456789012345:/STALE:/z; export P${NL}Q=/aaaaaaaaaaaaa:; export Q${NL}Q=/aaaaaaaaaaaaa:/c; export Q" \
      'add P /z\nset Q /aaaaaaaaaaaaa:\nadd Q /c\n'
   s "escaped newline on stdin"      sh - "V=a'${NL}'b; export V${NL}W=1; export W" 'set V a\\\nb\nset W 1\n'
   s "add sees an earlier set (1.4 fix)" sh /old "P=/x; export P${NL}P=/x:/y; export P" \
      'set P /x\nadd P /y\n'
   s "different variables stay separate" sh - "P=/p; export P${NL}Q=/q; export Q${NL}P=/p:/r; export P" \
      'add P /p\nadd Q /q\nadd P /r\n'
   s "value escaped only once when re-read" sh - "P=/a\\ b; export P${NL}P=/a\\ b:/c; export P" \
      'add P /a\\ b\nadd P /c\n'

   # Unlike the command line, errors on stdin do not stop the run
   s "unknown directive, then carries on" sh - \
      "V=1; export V <stderr: $ENVV: unknown directive frob>" 'frob a b\nset V 1\n'
   s "missing arguments, then carries on" sh - \
      "V=1; export V <stderr: $ENVV: not enough arguments in command>" 'set V\nset V 1\n'
   s "a word after the position is read as a new directive" sh - \
      "P=/a; export P <stderr: $ENVV: not enough arguments in command>" 'add P /a 1 junk\n'

   X=`repeat x 5000`
   s "5000-character value on stdin (issue #7)" sh - "V=$X; export V${NL}W=1; export W" "set V $X\\nset W 1\\n"
   s "5000-character value ended by EOF" sh - "V=$X; export V" "set V $X"
   X=`repeat v 1000`
   s "1000-character variable name on stdin" sh - "$X=1; export $X" "set $X 1\\n"

   # Input buffers grow by doubling, so go past several boundaries
   bad=
   n=1
   while [ $n -le 300 ]; do
      X=`repeat x $n`
      printf '%s\n' "set V $X" "set W 1" >in
      run sh -
      [ "`result`" = "V=$X; export V${NL}W=1; export W" ] || bad="$bad $n"
      n=$((n+1))
   done
   assert_eq "set on stdin at every value length 1-300" "" "$bad"

   # Issue #1: heap overflow, which showed up only at certain total lengths
   bad=
   printf 'add P /new\nadd P /new2\n' >in
   n=1
   while [ $n -le 300 ]; do
      X=`repeat x $n`
      run sh "$X"
      [ "`result`" = "P=$X:/new; export P${NL}P=$X:/new:/new2; export P" ] || bad="$bad $n"
      n=$((n+1))
   done
   assert_eq "add on stdin at every path length 1-300 (issue #1)" "" "$bad"
fi

#----------------------------------------------------------------------
section "output evaluated by real shells"
#----------------------------------------------------------------------
# Everything above compares text.  Here the output goes through whichever
# shells are installed, checking that the variables really end up right.
# There are two ways to use it: sourcing a file of envv output, and the
# eval `envv ...` idiom.  The idiom's unquoted backquotes make the shell
# itself squash tabs and newlines, and csh expand
# braces, so its test string omits them.
PLAIN='a\b"c'\''d!e$f%g^h&i*j(k)l[m]n<o>p`s~t|u v;w?x  y z#1'
SPECIAL="$PLAIN	{q} r{s,t}${NL}#end"
export PLAIN SPECIAL
unset P Q V 2>/dev/null
cat >rt.sh <<'END'
"$ENVV" set S "$SPECIAL" >s.out
. ./s.out
eval `"$ENVV" set V "$PLAIN"`
eval `"$ENVV" local L 1`
P=/a:/b; export P
eval `"$ENVV" add P "/my dir" 2`
eval `"$ENVV" del P /a`
if [ -z "$NO_STDIN" ]; then
   eval `printf 'set A 1\nadd Q /x\nadd Q /y 1\n' | "$ENVV" -s`
else
   A=1; Q=/y:/x; export A Q
fi
printf '%s\n' "$L"
printenv L
for x in S V P A Q; do printenv $x; done
END
cat >rt.csh <<'END'
"$ENVV" set S $SPECIAL:q >s.out
source ./s.out
eval `"$ENVV" set V "$PLAIN"`
eval `"$ENVV" local L 1`
setenv P /a:/b
eval `"$ENVV" add P "/my dir" 2`
eval `"$ENVV" del P /a`
if (! $?NO_STDIN) then
   eval `printf 'set A 1\nadd Q /x\nadd Q /y 1\n' | "$ENVV" -s`
else
   setenv A 1
   setenv Q /y:/x
endif
echo $L
printenv L
printenv S
printenv V
printenv P
printenv A
printenv Q
END
WANT="1$NL$SPECIAL$NL$PLAIN$NL/my dir:/b${NL}1$NL/y:/x"
: >in; run sh -
if [ "$RC" -ne 0 ]; then NO_STDIN=1; export NO_STDIN; fi
for x in sh bash dash ksh mksh zsh csh tcsh; do
   full=`command -v $x 2>/dev/null` || { skip "$x is not installed"; continue; }
   case $x in
      *csh) script=rt.csh; opt=-f ;;
      *)    script=rt.sh; opt= ;;
   esac
   GOT=`SHELL=$full "$full" $opt ./$script 2>&1`
   assert_eq "round trip through $x" "$WANT" "$GOT"
done

#----------------------------------------------------------------------
printf '%s: %d passed, %d failed, %d skipped\n' \
   "`basename "$ENVV"`" $PASS $FAIL $SKIP
[ $FAIL -eq 0 ]
