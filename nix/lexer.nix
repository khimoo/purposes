# Turns DSL text into a list of tokens { type; text; line; column; }.
#
# The scan goes line by line, because std::regex recurses once per character and
# because a fence turns the following lines into data. A lexical error is a
# token too, so that an earlier syntax error is reported first.
let
  inherit (builtins)
    elemAt
    filter
    foldl'
    fromJSON
    genList
    head
    isString
    length
    match
    replaceStrings
    split
    stringLength
    substring
    ;
  value = import ./value.nix;
  unicode = fromJSON (builtins.readFile ./unicode.json);

  char = escape: fromJSON ''"${escape}"'';
  rest = start: text: substring start (-1) text;

  # Unicode spaces beyond ASCII, each a multi-byte string.
  wideSpace = builtins.concatStringsSep "|" (
    map char (
      [
        "\\u00a0"
        "\\u1680"
        "\\u202f"
        "\\u205f"
        "\\u3000"
      ]
      ++ genList (n: "\\u200${substring n 1 "0123456789a"}") 11
    )
  );
  asciiSpace = char " \\t\\r\\f\\u000b";
  space = "([${asciiSpace}]|${wideSpace})";

  # Every ASCII character that cannot occur in a name or integer. Its negation
  # also matches each byte of a multi-byte character.
  special = char "\\u0001-,./:-@[-^`{-\\u007f";
  body = "([^\"\\\\${char "\\u0001-\\u001a"}]|\\\\[!-~]|\\\\${space}+\\\\)*";
  token = "(${
    builtins.concatStringsSep "|" [
      "#[^${char "\\r"}]*"
      "\"${body}\""
      "\"${body}\\\\${space}*$"
      "[^${special}]+"
      "<="
      "```+.*"
      "[^${asciiSpace}]"
    ]
  })";

  # Columns count code points, and a tab advances to the next multiple of eight.
  continuation = genList (
    n:
    substring 1 1 (
      char "\\u00${substring (n / 16) 1 "89ab"}${substring (n - n / 16 * 16) 1 "0123456789abcdef"}"
    )
  ) 64;
  blank = map (_: "") continuation;
  width = text: stringLength (replaceStrings continuation blank text);
  advance =
    column: text:
    let
      parts = filter isString (split "\t" text);
    in
    foldl' (at: part: at + 8 - (at - 1 - (at - 1) / 8 * 8) + width part) (column + width (head parts)) (
      builtins.tail parts
    );

  characters =
    text:
    let
      size =
        at:
        let
          byte = substring at 1 text;
        in
        if byte < char "\\u0080" then
          1
        else if byte < substring 0 1 (char "\\u0800") then
          2
        else if byte < substring 0 1 (char "\\ud800\\udc00") then
          3
        else
          4;
      starts = builtins.genericClosure {
        startSet = [ { key = 0; } ];
        operator =
          { key }: if key + size key < stringLength text then [ { key = key + size key; } ] else [ ];
      };
    in
    if text == "" then [ ] else map ({ key }: substring key (size key) text) starts;

  # UTF-8 preserves the order of code points, so the ranges compare as strings.
  within =
    ranges: c:
    let
      search =
        low: high:
        let
          middle = (low + high) / 2;
          range = elemAt ranges middle;
        in
        low < high
        && (
          if c < head range then
            search low middle
          else if elemAt range 1 < c then
            search (middle + 1) high
          else
            true
        );
    in
    search 0 (length ranges);
  isLetter = c: match "[A-Za-z_]" c != null || within unicode.letter c;
  isNameChar = c: match "[0-9-]" c != null || isLetter c || within unicode.number c;

  # The length of the longest prefix that is a name.
  nameLength =
    text:
    let
      chars = characters text;
      invalid = filter (i: !isNameChar (elemAt chars i)) (genList (i: i) (length chars));
    in
    if text == "" || !isLetter (head chars) then
      0
    else if invalid == [ ] then
      length chars
    else
      head invalid;
  isName =
    text:
    match "[A-Za-z_][A-Za-z0-9_-]*" text != null
    || (text != "" && nameLength text == length (characters text));

  classifyWord =
    text:
    let
      sign = match "(-?)(0*)([0-9]*)(.*)" text;
      digits = elemAt sign 2;
      limit = if head sign == "-" then "9223372036854775808" else "9223372036854775807";
      hasDigits = elemAt sign 1 != "" || digits != "";
      # Where the word stops being a name or an integer.
      valid =
        if match "-?[0-9].*" text != null then
          stringLength (head sign + elemAt sign 1 + digits)
        else if head sign == "-" then
          1
        else
          nameLength text;
      invalid = elemAt (characters text) valid;
    in
    if isName text then
      { type = "name"; }
    else if hasDigits && elemAt sign 3 == "" then
      if stringLength digits > 19 || (stringLength digits == 19 && digits > limit) then
        { error = "the integer ${text} does not fit in 64 bits"; }
      else
        {
          type = "integer";
          value = fromJSON (head sign + (if digits == "" then "0" else digits));
        }
    else if valid == length (characters text) then
      { error = "unexpected ${value.quote text}"; }
    else
      {
        error = "unexpected ${value.quote invalid}";
        offset = valid;
      };

  # String escapes follow Haskell: \n, \65, \x41, \o101, \SOH, \^A, the empty \&
  # and a gap of spaces between two backslashes.
  named = {
    "\\a" = 7;
    "\\b" = 8;
    "\\t" = 9;
    "\\n" = 10;
    "\\v" = 11;
    "\\f" = 12;
    "\\r" = 13;
    "\\\\" = 92;
    "\\\"" = 34;
    "\\'" = 39;
    "\\SP" = 32;
    "\\DEL" = 127;
  }
  // builtins.listToAttrs (
    genList (n: {
      name = "\\" + elemAt controlNames n;
      value = n;
    }) 32
  )
  // builtins.listToAttrs (
    genList (n: {
      name = "\\^" + substring n 1 "ABCDEFGHIJKLMNOPQRSTUVWXYZ";
      value = n + 1;
    }) 26
  );
  controlNames = filter isString (
    split " " "NUL SOH STX ETX EOT ENQ ACK BEL BS HT LF VT FF CR SO SI DLE DC1 DC2 DC3 DC4 NAK SYN ETB CAN EM SUB ESC FS GS RS US"
  );
  escape = "(\\\\(${space}+\\\\|&|[abfnrtv\\\\\"']|\\^[A-Z]|[0-9]+|o[0-7]+|x[0-9a-fA-F]+|${builtins.concatStringsSep "|" controlNames}|SP|DEL))";

  digitValue = {
    a = 10;
    b = 11;
    c = 12;
    d = 13;
    e = 14;
    f = 15;
    A = 10;
    B = 11;
    C = 12;
    D = 13;
    E = 14;
    F = 15;
  }
  // builtins.listToAttrs (
    genList (n: {
      name = toString n;
      value = n;
    }) 10
  );
  # Saturates above the last code point.
  number =
    base: digits:
    foldl' (n: i: if n > 1114111 then n else n * base + digitValue.${substring i 1 digits}) 0 (
      genList (i: i) (stringLength digits)
    );
  hex =
    n:
    let
      digit = k: substring (n / k - n / k / 16 * 16) 1 "0123456789abcdef";
    in
    "\\u${digit 4096}${digit 256}${digit 16}${digit 1}";
  # Null if a Nix string cannot hold the character.
  codePoint =
    n:
    if n == 0 || n > 1114111 || (n >= 55296 && n < 57344) then
      null
    else if n < 65536 then
      char (hex n)
    else
      char (hex (55296 + (n - 65536) / 1024) + hex (56320 + (n - 65536) - (n - 65536) / 1024 * 1024));

  unescape =
    raw:
    let
      expand =
        part:
        let
          text = head part;
          kind = substring 1 1 text;
        in
        if isString part then
          if match "[^\\\\]*" part != null then part else null
        else if named ? ${text} then
          codePoint named.${text}
        else if kind == "x" then
          codePoint (number 16 (rest 2 text))
        else if kind == "o" then
          codePoint (number 8 (rest 2 text))
        else if match "[0-9]" kind != null then
          codePoint (number 10 (rest 1 text))
        else
          "";
      parts = map expand (split escape raw);
    in
    if match "[^\\\\]*" raw != null then
      { value = raw; }
    else if builtins.elem null parts then
      { error = "invalid escape sequence in a string"; }
    else
      { value = builtins.concatStringsSep "" parts; };

  code = {
    mode = "code";
  };
  stop = {
    mode = "stop";
  };

  # Tokens of one line from the given column, and the mode of the next line.
  scan =
    line: column: text: isLast:
    let
      emit =
        state: raw: fields:
        state
        // {
          column = advance state.column raw;
          tokens = state.tokens ++ [
            (
              {
                inherit line;
                inherit (state) column;
                text = raw;
              }
              // fields
            )
          ];
        };
      reject =
        state: raw: offset: message:
        emit state raw {
          type = "error";
          column = state.column + offset;
          inherit message;
        }
        // {
          next = stop;
        };

      word =
        state: raw:
        let
          class = classifyWord raw;
        in
        if class ? error then reject state raw (class.offset or 0) class.error else emit state raw class;

      # A regular expression over bytes cannot exclude a multi-byte space.
      words =
        state: raw:
        foldl' (
          s: part:
          if part == "" then
            s
          else if isString part then
            word s part
          else
            s // { column = s.column + 1; }
        ) state (split "(${wideSpace})" raw);

      string =
        state: raw:
        let
          size = stringLength raw;
          closed = size > 1 && substring (size - 1) 1 raw == "\"";
          content = unescape (substring 1 (size - 2) raw);
        in
        if raw == "\"" then
          reject state raw 0 "unexpected end of string"
        else if !closed then
          state
          // {
            next = {
              mode = "gap";
              raw = head (match "\"(.*)\\\\${space}*" raw);
              inherit line;
              inherit (state) column;
            };
          }
        else if content ? error then
          reject state raw 0 content.error
        else
          emit state raw {
            type = "string";
            inherit (content) value;
          };

      fence =
        state: raw:
        if isLast || match "`+[ \t]*nix[ \t]*${char "\\r"}?" raw == null then
          reject state raw 0 "expected a ```nix block, where nix ends the line"
        else
          state
          // {
            next = {
              mode = "fence";
              size = stringLength (head (match "(`+).*" raw));
              inherit line;
              inherit (state) column;
            };
          };

      step =
        state: part:
        let
          raw = head part;
          first = substring 0 1 raw;
        in
        if isString part then
          state // { column = advance state.column part; }
        else if state.next.mode == "stop" || first == "#" then
          state
        else if first == "\"" then
          string state raw
        else if stringLength raw > 2 && first == "`" then
          fence state raw
        else if
          builtins.elem raw [
            "<="
            "("
            ")"
            "{"
            "}"
            "["
            "]"
            ","
            "."
            "="
          ]
        then
          emit state raw { type = raw; }
        else if match "[^${special}].*" raw != null then
          words state raw
        else
          reject state raw 0 "unexpected ${value.quote raw}";
    in
    foldl' step {
      inherit column;
      tokens = [ ];
      next = code;
    } (split token text);

  tokenize =
    source:
    let
      lines = filter isString (split "\n" source);
      last = length lines - 1;
      end = {
        line = last + 1;
        column = advance 1 (elemAt lines last);
        text = "";
      };

      continue =
        mode: index: text:
        let
          line = index + 1;
          isLast = index == last;
          unfinished =
            message:
            if isLast then
              {
                tokens = [
                  (
                    end
                    // {
                      type = "error";
                      inherit message;
                    }
                  )
                ];
                next = stop;
              }
            else
              {
                tokens = [ ];
                next = mode;
              };
          # The closing line may continue the rule after the backticks.
          closing = match "([ \t]*(`+))([ \t]*([,}${char "\\r"}].*)?)" text;
          resumed = scan line (advance 1 (head closing)) (elemAt closing 2) isLast;
          # A gap ends at a backslash, which stands in for an opening quote.
          gap = match "(${space}*)\\\\(.*)" text;
          joined = scan line (advance 1 (head gap)) ("\"" + elemAt gap 2) isLast;
          open = joined.next // {
            inherit (mode) line column;
            raw = mode.raw + "\\&" + joined.next.raw;
          };
          tail = head joined.tokens;
          whole = unescape (mode.raw + "\\&" + substring 1 (stringLength tail.text - 2) tail.text);
        in
        if mode.mode == "code" then
          scan line 1 text isLast
        else if mode.mode == "fence" then
          if closing != null && stringLength (elemAt closing 1) >= mode.size then
            resumed
            // {
              tokens = [
                {
                  type = "fence";
                  text = "```nix";
                  inherit (mode) line column;
                  value = builtins.concatStringsSep "" (
                    genList (i: elemAt lines (mode.line + i) + "\n") (index - mode.line)
                  );
                }
              ]
              ++ resumed.tokens;
            }
          else
            unfinished "the unsafe block opened on line ${toString mode.line} has no closing fence"
        else if gap == null then
          if match "${space}*" text != null then
            unfinished "unexpected end of string"
          else
            {
              tokens = [
                {
                  type = "error";
                  inherit line;
                  column = 1;
                  inherit text;
                  message = "expected a backslash that ends the string gap";
                }
              ];
              next = stop;
            }
        else if joined.tokens == [ ] then
          if isLast then unfinished "unexpected end of string" else joined // { next = open; }
        else if tail.type == "error" then
          joined
        else
          joined
          // {
            tokens = [
              (
                tail
                // {
                  inherit (mode) line column;
                }
                // (
                  if whole ? error then
                    {
                      type = "error";
                      message = whole.error;
                    }
                  else
                    whole
                )
              )
            ]
            ++ builtins.tail joined.tokens;
          };

      at =
        index: mode:
        let
          result = continue mode index (elemAt lines index);
        in
        {
          key = index;
          inherit (result) tokens next;
        };
      steps = builtins.genericClosure {
        startSet = [ (at 0 code) ];
        operator =
          step:
          # Forcing the mode here keeps the chain of lines off the stack.
          if builtins.seq step.next step.key == last || step.next.mode == "stop" then
            [ ]
          else
            [ (at (step.key + 1) step.next) ];
      };
      dangling = (elemAt steps (length steps - 1)).next.mode == "gap";
    in
    builtins.concatMap (step: step.tokens) steps
    ++ (
      if dangling then
        [
          (
            end
            // {
              type = "error";
              message = "unexpected end of string";
            }
          )
        ]
      else
        [ ]
    )
    ++ [ (end // { type = "end"; }) ];
in
{
  inherit isName tokenize;
}
