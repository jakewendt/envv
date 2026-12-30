/***************************************************************/
/*                                                             */
/*  ENVV.C                                                     */
/*                                                             */
/*  Program to manipulate environment variables in a           */
/*  shell-independent way.                                     */
/*                                                             */
/*  Copyright (C) 1994-2011 by Roaring Penguin Software Inc.   */
/*  http://www.roaringpenguin.com                              */
/*  dfs@roaringpenguin.com                                     */
/*                                                             */
/*  Usage:                                                     */
/*  eval `envv choose sh-name csh-name`                        */
/*  eval `envv set ENVVAR value`                               */
/*  eval `envv local VAR value`                                */
/*  eval `envv add PATHVAR dir [position]`                     */
/*  eval `envv del PATHVAR dir`                                */
/*  eval `envv move PATHVAR dir position`                      */
/*                                                             */
/*  Options:                                                   */
/*   -e = don't escape shell chars                             */
/*   -s = put trailing semicolon after each command.           */
/*   -h = display usage information                            */
/*                                                             */
/*  If no commands given on command line, read from stdin      */
/*                                                             */
/***************************************************************/
#define VERSION "1.9"
#define _POSIX_C_SOURCE 200809L

/* For strdup prototype */
#define _SVID_SOURCE 1

#include <ctype.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <pwd.h>
#include <sys/types.h>
#include <string.h>
#include <strings.h>
#include <stdlib.h>
#include <unistd.h>

/* The components of a colon-separated path list */
char **PathComp;
int NumComponents;

/* Possible types of shells */
#define NO_SH    -1
#define SH_LIKE  0
#define CSH_LIKE 1

/* Possible directives */
#define NO_D  -1
#define D_SET  0
#define D_MOVE 1
#define D_ADD  2
#define D_DEL  3
#define D_CHOOSE 4
#define D_LOCAL 5

/* Positions */
#define NO_P  0

typedef struct {
   char *name;
   int type;
} ShellType;

ShellType Shells[] = {
    { "ash",  SH_LIKE },
    { "bash", SH_LIKE },
    { "csh",  CSH_LIKE },
    { "dash", SH_LIKE },
    { "ksh",  SH_LIKE },
    { "mksh", SH_LIKE },
    { "rsh",  SH_LIKE },
    { "sh",   SH_LIKE },
    { "tcsh", CSH_LIKE },
    { "zsh",  SH_LIKE },
    { NULL,   NO_SH }
};

/* A list of all the characters which should be escaped */
char *escape = "\\\"'!$%^&*()[]<>{}`~| ;?\t#";
static int ShouldEscape = 1;

/* A newline can't be escaped with just a backslash; it must be quoted,
   and csh wants the backslash as well.  Set in main() */
static char *QuotedNewline = "'\n'";

/* Trailing semicolon? */
char *TrailingSemi = "\n";

/* Was command supplied on cmd. line? */
static int UseCmdLine;

/* Command-line arguments */
int Argc;
char **Argv;
int FirstArg;

/* Global vars for directives, args, etc. */
/* These point into Argv, or to malloc'd tokens if reading from stdin */
char *Directive;
char *Var;
char *Val;
char *Pos;
int ArgsSupplied;

/* Function Prototypes */
void Init (int argc, char *argv[]);
int FigureShellTypeFromName (char *s);
int GetShellType (void);
void DoSetenv (const char *var, const char *val, int shell, int local);
void DoAdd (const char *var, const char *val, int shell, int pos);
void DoDel (const char *var, const char *val, int shell);
void DoMove (const char *var, const char *val, int shell, int pos);
void DoChoose (const char *val1, const char *val2, int shell);
int SplitPath (char *path);
int FindCurPos (const char *dir);
void PrintEscaped (const char *s, int colon);
void PathManip (const char *var, const char *dir, int shell, int pos, int what);
void Usage (const char *name);
int ComparePathElements (const char *p1, const char *p2);
int GetCommand (void);
int ReadEscapedToken (char **token, int eoln_flag);
int ReadCmdFromStdin (void);

/***************************************************************/
/*                                                             */
/*  PrintEscaped                                               */
/*                                                             */
/*  Print a string, escaping shell chars.  A baroque set of    */
/*  params:  If colon is 0, reset internal flag.  If it's 1,   */
/*  and internal flag is reset, then set internal flag.  If it */
/*  is 1 and internal flag is set, print a colon before string */
/*                                                             */
/***************************************************************/
void PrintEscaped(const char *s, int colon)
{
   static int internal_flag = 0;

   if (!colon) internal_flag = 0;

   if (!s || !*s) return;

   if (colon) {
      if (internal_flag) putchar(':');
      else internal_flag = 1;
   }
   while (*s) {
      if (ShouldEscape && *s == '\n') {
	 fputs(QuotedNewline, stdout);
      } else {
	 if (ShouldEscape && strchr(escape, *s)) putchar('\\');
	 putchar(*s);
      }
      s++;
   }
}

/***************************************************************/
/*                                                             */
/*  GetShellType                                               */
/*                                                             */
/*  Get the type of the user's shell.  First, look for SHELL   */
/*  environment variable.  If that doesn't work, use getpwuid  */
/*                                                             */
/***************************************************************/
int GetShellType(void)
{
   char *s;
   int type;
   struct passwd *pw;

   s = getenv("SHELL");

   type = FigureShellTypeFromName(s);
   if (type != NO_SH) return type;

   /* Didn't work -- use getpwuid */
   pw = getpwuid(geteuid());
   if (pw)
      type = FigureShellTypeFromName(pw->pw_shell);

   return type;
}

/***************************************************************/
/*                                                             */
/*  FigureShellTypeFromName                                    */
/*                                                             */
/*  Given the name of a shell, figure out if it's like sh or   */
/*  csh.                                                       */
/*                                                             */
/***************************************************************/
int FigureShellTypeFromName(char *s)
{
   int i;
   char *t;

   if (!s) return NO_SH;

   /* Move past the last '/' in the shell name */
   for (t=s; *s; s++)
     if (*s == '/') t=s+1;

   /* Figure out the type of shell */
   for (i=0; Shells[i].name; i++)
     if (!strcmp(t, Shells[i].name)) return Shells[i].type;

   /* Didn't match anything */
   return NO_SH;
}

/***************************************************************/
/*                                                             */
/*  ComparePathElements                                        */
/*                                                             */
/*  Return 0 if two path elements are the same, non-zero       */
/*  otherwise.  Trailing slashes do not participate in the     */
/*  comparison.                                                */
/*                                                             */
/***************************************************************/
int ComparePathElements(const char *p1, const char *p2)
{
   while (*p1) {
      if (*p1 != *p2) break;
      p1++;
      p2++;
   }

   /* Trailing slashes don't count */
   if ((*p1 != '/' && *p1 != 0) ||
       (*p2 != '/' && *p2 != 0)) {
      return (*p1 - *p2);
   }

   while(*p1 == '/') p1++;
   while(*p2 == '/') p2++;
   return (*p1 - *p2);

}

/***************************************************************/
/***************************************************************/
/***************************************************************/
/***                                                         ***/
/***                        MAIN PROGRAM                     ***/
/***                                                         ***/
/***************************************************************/
/***************************************************************/
/***************************************************************/
int main(int argc, char *argv[])
{
   int what;
   int pos;
   int shell;

   Init(argc, argv);

   shell = GetShellType();
   if (shell == NO_SH) {
      fprintf(stderr, "%s: Can't figure out shell type!\n", argv[0]);
      return 1;
   }
   if (shell == CSH_LIKE) QuotedNewline = "'\\\n'";

   while(1) {
      what = NO_D;
      pos = NO_P;
      if (!GetCommand()) return 0;
      if (ArgsSupplied < 3) {
	 if (UseCmdLine) {
	    Usage(Argv[0]);
	    return 1;
	 } else {
	    fprintf(stderr, "%s: not enough arguments in command\n", Argv[0]);
	 }
	 continue;
      }
      if      (!strcasecmp(Directive, "set"))    what = D_SET;
      else if (!strcasecmp(Directive, "add"))    what = D_ADD;
      else if (!strcasecmp(Directive, "del"))    what = D_DEL;
      else if (!strcasecmp(Directive, "move"))   what = D_MOVE;
      else if (!strcasecmp(Directive, "choose")) what = D_CHOOSE;
      else if (!strcasecmp(Directive, "local"))  what = D_LOCAL;

      if (what == NO_D) {
	 if (UseCmdLine) {
	    Usage(argv[0]);
	    return 1;
	 } else {
	    fprintf(stderr, "%s: unknown directive %s\n", Argv[0], Directive);
	    continue;
	 }
      }

      if (ArgsSupplied >= 4) pos = atoi(Pos);

      switch(what) {
       case D_SET:  DoSetenv(Var, Val, shell, 0); break;
       case D_LOCAL: DoSetenv(Var, Val, shell, 1); break;
       case D_CHOOSE: DoChoose(Var, Val, shell); break;
       case D_ADD:
       case D_DEL:
       case D_MOVE: PathManip(Var, Val, shell, pos, what); break;
       default: fprintf(stderr, "%s: internal error - unknown directive %d\n",
			Argv[0], what);
      }
   }
   return 0;
}

/***************************************************************/
/*                                                             */
/*  DoSetenv                                                   */
/*                                                             */
/*  Issue the command to set an environment variable.          */
/*  Escape shell characters that may cause problems.           */
/*                                                             */
/***************************************************************/
void DoSetenv(const char *var, const char *val, int shell, int local)
{
   char *envstr;

   switch(shell) {
    case SH_LIKE:
      printf("%s=", var);
      PrintEscaped(val, 0);
      if (!local)
	printf("; export %s", var);
      printf(TrailingSemi);
      break;

    case CSH_LIKE:
      if (!local)
	printf("setenv %s ", var);
      else
	printf("set %s=", var);

      PrintEscaped(val, 0);
      printf(TrailingSemi);
      break;

    default:
      fprintf(stderr, "%s: internal error - bad shell value %d\n", Argv[0], shell);
   }

   /* If not reading from cmd line, set the value in the environment */
   if (!UseCmdLine) {
      envstr = malloc(strlen(var)+strlen(val)+2);
      if (envstr) {
	 sprintf(envstr, "%s=%s", var, val);
	 putenv(envstr);
      } else {
	 fprintf(stderr, "%s: out of memory!\n", Argv[0]);
	 exit(1);
      }
   }
      
   return;
}

/***************************************************************/
/*                                                             */
/*  SplitPath                                                  */
/*                                                             */
/*  Split a colon-separated path list into its components      */
/*                                                             */
/***************************************************************/
int SplitPath(char *path)
{
   char *s;
   size_t max = 1;

   NumComponents = 0;
   if(!path) return 0;

/* Each colon can start at most one more component */
   for (s=path; *s; s++)
      if (*s == ':') max++;

   free(PathComp);
   PathComp = malloc(max * sizeof(*PathComp));
   if (!PathComp) {
      fprintf(stderr, "%s: out of memory!\n", Argv[0]);
      exit(1);
   }

/* Strip leading colons, if any */
   while(*path == ':') path++;
   if (!*path) return 0;

   NumComponents = 1;
   PathComp[0] = path;
   while(*path) {
      if (*path == ':') {
	 *path++ = 0;
	 while (*path == ':') path++;
	 if (*path) {
	    PathComp[NumComponents] = path;
	    NumComponents++;
         }
      }
      /* A trailing colon leaves us on the final NUL: don't step over it */
      if (*path) path++;
   }
   return NumComponents;
}

/***************************************************************/
/*                                                             */
/*  FindCurPos                                                 */
/*                                                             */
/*  Find the current position of a dir in current split path.  */
/*  Return 0 if not in current path.                           */
/*                                                             */
/***************************************************************/
int FindCurPos(const char *dir)
{
   int i;
   for (i=0; i<NumComponents; i++)
     if (!ComparePathElements(dir, PathComp[i])) return i+1;

   return NO_P;
}

/***************************************************************/
/*                                                             */
/*  PathManip                                                  */
/*                                                             */
/*  Manipulate the components of a path.                       */
/*                                                             */
/***************************************************************/
void PathManip(const char *var, const char *dir, int shell, int pos, int what)
{
   int curpos;
   char *path;
   int i, j;
   char *envstr = NULL;
   char *s;
   int oldpathlen;
   int newpathlen;

   /* Get current value of var */
   path = getenv(var);

   if(path) {
      oldpathlen = strlen(path);
      path = strdup(path); /* Our brain-dead system doesn't have a
				     proper prototype for strdup */
      if (!path) {
	 fprintf(stderr, "%s: out of memory!\n", Argv[0]);
	 exit(1);
      }
   } else {
      oldpathlen = 0;
   }

   /* Split the path into its components */
   (void) SplitPath(path);

   /* Find current pos of dir */
   curpos = FindCurPos(dir);

   /* If it's 'add' and dir already exists in path, do nothing if pos
      not specified.  If pos specified, OR trailing slashes
      don't match, convert to 'move' */
   if (what == D_ADD && curpos != NO_P) {
      if (pos == NO_P && strcmp(dir, PathComp[curpos-1])) {
	 pos = curpos;
      }
      if (pos == NO_P) {
	 free(path);
	 return;
      }
      what = D_MOVE;
   }

   /* If it's 'del' or 'move' and dir does not exist in path, do nothing */
   if ((what == D_MOVE || what == D_DEL) && curpos == NO_P) {
      free(path);
      return;
   }
   if (pos == NO_P) {
      if (what == D_MOVE) {
	 fprintf(stderr, "%s: position must be supplied for 'move'\n", Argv[0]);
	 free(path);
	 return;
      }
      pos = curpos;
   }

   /* If we are taking input from stdin, we must modify our environment
      to reflect the updated path, so that multiple ADD, DEL, etc.
      commands work properly.  If we don't do this, only the last
      path manipulation command has any effect, since PathManip re-reads
      the value from the environment each time it is called. */

   if (!UseCmdLine) {
      /* Max. length is: Length of var name + '=' + oldpath + ':' + component + ':'
	 + '\0' */
      newpathlen = oldpathlen + 4 + strlen(var) + strlen(dir);
      envstr = (char *) malloc(newpathlen);
      if (!envstr) {
	 fprintf(stderr, "%s: out of memory!\n", Argv[0]);
	 exit(1);
      }
      sprintf(envstr, "%s=", var);
      s = envstr + strlen(envstr);
   }
   /* Print the path components */
   switch(shell) {
    case SH_LIKE: printf("%s=", var); break;
    case CSH_LIKE: printf("setenv %s ", var); break;
   }

   /* Reset colon flag */
   PrintEscaped(NULL, 0);

   /* Do it! */
   for (i=0; i<NumComponents; i++) {
      j = i+1;
      switch(what) {
       case D_DEL:
	 if (curpos != j) {
	    PrintEscaped(PathComp[i],1);
	    if (!UseCmdLine) {
	       sprintf(s, "%s:", PathComp[i]);
	       s += strlen(s);
	    }
	 }
	 break;

       case D_MOVE:
	 if (pos < curpos) {
	    if (pos == j) {
	       PrintEscaped(dir, 1);
	       if (!UseCmdLine) {
		  sprintf(s, "%s:", dir);
		  s += strlen(s);
	       }
	    }
	    if (j != curpos) {
	       PrintEscaped(PathComp[i],1);
	       if (!UseCmdLine) {
		  sprintf(s, "%s:", PathComp[i]);
		  s += strlen(s);
	       }
	    }
         } else {
	    if (j != curpos) {
	       PrintEscaped(PathComp[i],1);
	       if (!UseCmdLine) {
		  sprintf(s, "%s:", PathComp[i]);
		  s += strlen(s);
	       }
	    }
	    if (pos == j) {
	       PrintEscaped(dir, 1);
	       if (!UseCmdLine) {
		  sprintf(s, "%s:", dir);
		  s += strlen(s);
	       }
	    }
	 }
	 break;

       case D_ADD:
	 if (pos == j) {
	    PrintEscaped(dir, 1);
	    if (!UseCmdLine) {
	       sprintf(s, "%s:", dir);
	       s += strlen(s);
	    }
	 }
	 PrintEscaped(PathComp[i], 1);
	 if (!UseCmdLine) {
	    sprintf(s, "%s:", PathComp[i]);
	    s += strlen(s);
	 }
      }
   }

   /* Check ADD with no pos, or pos out of range */
   if ((what == D_ADD || what == D_MOVE) && (pos < 1 || pos > NumComponents)) {
      PrintEscaped(dir, 1);
      if (!UseCmdLine) {
	 sprintf(s, "%s:", dir);
	 s += strlen(s);
      }
   }

   /* If reading from a file, chew off the final colon in the new path
      and put it in environment.  If the path is now empty there is no
      colon, and the '=' must stay: putenv("VAR") is not portable. */
   if (!UseCmdLine) {
      if (s[-1] == ':') *--s = 0;
      putenv(envstr);
   }


   switch(shell) {
    case SH_LIKE: printf("; export %s%s", var, TrailingSemi); break;
    case CSH_LIKE: printf(TrailingSemi); break;
   }
   free(path);
   return;
}

/***************************************************************/
/*                                                             */
/*  DoChoose                                                   */
/*                                                             */
/*  Simple-minded:  If shell is 0, print val1, else print val2 */
/*                                                             */
/***************************************************************/
void DoChoose(const char *val1, const char *val2, int shell)
{
   switch(shell) {
      case SH_LIKE:
         PrintEscaped(val1, 0);
	 printf(TrailingSemi);
	 break;

     case CSH_LIKE:
	 PrintEscaped(val2, 0);
	 printf(TrailingSemi);
	 break;

     default:
	 fprintf(stderr, "%s: DoChoose - bad value for shell %d\n", Argv[0], shell);
	 break;
   }
}


/***************************************************************/
/*                                                             */
/*  Usage - print usage instructions                           */
/*                                                             */
/***************************************************************/
void Usage(const char *name)
{
   fprintf(stderr, "%s (version %s) Copyright 1994-2011 by Roaring Penguin Software Inc.\n\n",
	   name, VERSION);
   fprintf(stderr, "Usage:\n");
   fprintf(stderr, "   %s [options] set var value\n", name);
   fprintf(stderr, "   %s [options] local var value\n", name);
   fprintf(stderr, "   %s [options] add pathvar dir [pos]\n", name);
   fprintf(stderr, "   %s [options] move pathvar dir pos\n", name);
   fprintf(stderr, "   %s [options] del pathvar dir\n", name);
   fprintf(stderr, "   %s [options] choose sh_choice csh_choice\n", name);
   fprintf(stderr, "\nOptions:\n");
   fprintf(stderr, "   -e = Do not escape shell meta-characters\n");
   fprintf(stderr, "   -s = Put trailing semicolon after each command\n");
   fprintf(stderr, "   -h = Display usage information\n");
   fprintf(stderr, "\nIf no directives are given on command line, they\n");
   fprintf(stderr, "are read from stdin.  Multiple directives may be\n");
   fprintf(stderr, "issued this way.\n");
   exit(1);
}

/***************************************************************/
/*                                                             */
/* Init                                                        */
/*                                                             */
/* Read command-line args and options.                         */
/*                                                             */
/***************************************************************/
void Init(int argc, char *argv[])
{
   int i;
   char *s;

   /* Set global vars */
   Argc = argc;
   Argv = argv;

   /* Get the options */
   for (i=1; i<argc; i++) {
      if (*argv[i] != '-') break;
      s = argv[i]+1;
      while(*s) {
	 switch (*s) {
	  case 'e':
	  case 'E':
	    ShouldEscape = 0;
	    break;

	  case 'h':
	  case 'H':
	    Usage(argv[0]);
	    exit(1);

	  case 's':
	  case 'S':
	    TrailingSemi = " ;\n";
	    break;

	  default:
	    fprintf(stderr, "%s: Unknown option '%c'\n", argv[0], *s);
	    break;
	 }
	 s++;
      }
   }

   /* 'i' holds index of first argument. */
   FirstArg = i;
   if (FirstArg < argc) UseCmdLine = 1;
   else UseCmdLine = 0;
}

/***************************************************************/
/*                                                             */
/*  GetCommand                                                 */
/*                                                             */
/*  Get a command, either from stdin or the command line.      */
/*  Return 1 for success, 0 for failure.                       */
/*                                                             */
/***************************************************************/
int GetCommand(void)
{
   ArgsSupplied = 0;

   if (UseCmdLine == 1) {
      UseCmdLine = 2;
      if (Argc > FirstArg) {
	 Directive = Argv[FirstArg];
	 ArgsSupplied++;
      }
      if (Argc > FirstArg+1) {
	 Var = Argv[FirstArg+1];
	 ArgsSupplied++;
      }
      if (Argc > FirstArg+2) {
	 Val = Argv[FirstArg+2];
	 ArgsSupplied++;
      }
      if (Argc > FirstArg+3) {
	 Pos = Argv[FirstArg+3];
	 ArgsSupplied++;
      }
      return 1;
   } else if (UseCmdLine > 1) {
      return 0;
   } else {
      return ReadCmdFromStdin();
   }
}

/***************************************************************/
/*                                                             */
/* ReadCmdFromStdin                                            */
/*                                                             */
/* Read a command from stdin, handling backslash-escaped chars */
/*                                                             */
/***************************************************************/
int ReadCmdFromStdin(void)
{
   /* Try reading the directive first */
   if (!ReadEscapedToken(&Directive, 0)) return 0;

   ArgsSupplied = 1;

   /* Read var, value and pos */
   if (ReadEscapedToken(&Var, 1)) {
      ArgsSupplied++;
      if (ReadEscapedToken(&Val, 1)) {
	 ArgsSupplied++;
	 if (ReadEscapedToken(&Pos, 1)) ArgsSupplied++;
      }
   }
   return 1;
}

/***************************************************************/
/*                                                             */
/* ReadEscapedToken                                            */
/*                                                             */
/* Read a token of any length from stdin into malloc'd memory, */
/* replacing (and freeing) the previous *token.                */
/*                                                             */
/***************************************************************/
int ReadEscapedToken(char **token, int eoln_flag)
{
   static int seen_eoln = 0;
   size_t nread = 0;
   size_t size = 0;
   char *buf = NULL;
   char *newbuf;
   int ch;

   if (!eoln_flag) seen_eoln = 0;

/* Reached the end of current line -- return 0 */
   if (seen_eoln) return 0;

/* Skip whitespace */
   ch = getchar();
   if (ch == EOF) return 0;
   while (isspace(ch)) {
      if (ch == '\n' && eoln_flag) {
	 seen_eoln = 1;
	 return 0;
      }
      ch = getchar();
   }

/* Read escaped chars up to whitespace; EOF ends a token just as well */
   while (ch != EOF && !isspace(ch)) {
      if (ch == '\\') {
	 ch = getchar();
	 if (ch == EOF) break;
      }

      /* Always leave room for the final NUL */
      if (nread + 1 >= size) {
	 size = size ? size * 2 : 64;
	 newbuf = realloc(buf, size);
	 if (!newbuf) {
	    fprintf(stderr, "%s: out of memory!\n", Argv[0]);
	    exit(1);
	 }
	 buf = newbuf;
      }
      buf[nread++] = ch;
      ch = getchar();
   }

   if (nread == 0) return 0; /* EOF, and no token */

   if (ch == '\n' || ch == EOF) seen_eoln = 1;
   buf[nread] = 0;
   free(*token);
   *token = buf;
   return 1;
}
