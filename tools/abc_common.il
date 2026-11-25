;=============================================================================
; AB-Consult - Shared Common Helpers for Cadence PCB Editor 23.1
; Consolidated string, path, environment, Option A naming, execution-context,
; board/layer/state, CLI argument parsing, and diagnostics utilities.
;=============================================================================

unless( boundp('_abcLastResults) && tablep(_abcLastResults)
  _abcLastResults = makeTable("abcLastResults" nil)
)

unless( boundp('_abcTmpSeq) && fixp(_abcTmpSeq)
  _abcTmpSeq = 0
)

;-----------------------------------------------------------------------------
; String, Environment, and Path Helpers
;-----------------------------------------------------------------------------

procedure( _abcTrim(val)
  let( (s n i j)
    cond(
      (null(val) s = "")
      (stringp(val) s = val)
      (symbolp(val) s = symbolToString(val))
      (t s = sprintf(nil "%L" val))
    )
    n = strlen(s)
    i = 1
    while( i <= n && member(substring(s i 1) '(" " "\t" "\n" "\r"))
      i++
    )
    j = n
    while( j >= i && member(substring(s j 1) '(" " "\t" "\n" "\r"))
      j--
    )
    if( i > j then "" else substring(s i (j - i + 1)))
  )
)

procedure( _abcGetEnvString(varName)
  let( (v clean)
    v = axlGetVariable(varName)
    if( stringp(v) then
      clean = _abcTrim(v)
      if( clean != "" then clean else nil)
    else
      nil
    )
  )
)

procedure( _abcStripTrailingSlash(dirPath)
  let( (s n)
    s = axlOSSlash(_abcTrim(dirPath))
    n = strlen(s)
    while( n > 1 && substring(s n 1) == "/" && !(n == 3 && substring(s 2 2) == ":/")
      s = substring(s 1 (n - 1))
      n = strlen(s)
    )
    s
  )
)

procedure( _abcJoinPath(basePath relPath)
  let( (base rel)
    base = _abcStripTrailingSlash(basePath)
    rel = axlOSSlash(_abcTrim(relPath))
    while( strlen(rel) >= 1 && substring(rel 1 1) == "/"
      rel = if( strlen(rel) > 1 then substring(rel 2 (strlen(rel) - 1)) else "" )
    )
    cond(
      (base == "" _abcStripTrailingSlash(rel))
      (rel == "" base)
      (base == "/" _abcStripTrailingSlash(strcat("/" rel)))
      (rexMatchp("/$" base) _abcStripTrailingSlash(strcat(base rel)))
      (t _abcStripTrailingSlash(strcat(base "/" rel)))
    )
  )
)

procedure( _abcIsAbsPath(filePath)
  let( (norm)
    norm = axlOSSlash(_abcTrim(filePath))
    pcreMatchp("^[A-Za-z]:" norm) || pcreMatchp("^/" norm)
  )
)

procedure( _abcResolvePath(relOrAbs baseDir)
  let( (clean norm base)
    clean = _abcTrim(relOrAbs)
    base = _abcStripTrailingSlash(baseDir)
    cond(
      (clean == "" || clean == "."
        base
      )
      (_abcIsAbsPath(clean)
        _abcStripTrailingSlash(clean)
      )
      (t
        norm = axlOSSlash(clean)
        while( strlen(norm) >= 2 && substring(norm 1 2) == "./"
          norm = substring(norm 3 (strlen(norm) - 2))
        )
        if( norm == "" || norm == "." then
          base
        else
          _abcJoinPath(base norm)
        )
      )
    )
  )
)

procedure( _abcGetBrdDir()
  let( (drawing parts brdDir)
    drawing = axlGetDrawingName()
    when( stringp(drawing) && drawing != ""
      parts = axlDMFileParts(drawing)
      when( parts && stringp(car(parts)) && car(parts) != ""
        brdDir = car(parts)
      )
    )
    unless( brdDir
      brdDir = getWorkingDir()
    )
    _abcStripTrailingSlash(brdDir)
  )
)

procedure( _abcGetPackageRoot()
  if( boundp('abConsultRoot) && stringp(abConsultRoot) && abConsultRoot != "" then
    _abcStripTrailingSlash(abConsultRoot)
  else
    _abcStripTrailingSlash(getWorkingDir())
  )
)

procedure( _abcResolveOutputDir(outputDir @optional (brdDir nil))
  let( (base clean)
    base = if( stringp(brdDir) && _abcTrim(brdDir) != "" then
      _abcStripTrailingSlash(brdDir)
    else
      _abcGetBrdDir()
    )
    clean = _abcTrim(outputDir)
    if( clean == "" then
      _abcJoinPath(base "output")
    else
      _abcResolvePath(clean base)
    )
  )
)

procedure( _abcEnsureDir(dirPath)
  let( (norm isUnc parts cur seg ok)
    norm = _abcStripTrailingSlash(dirPath)
    if( norm == "" then
      nil
    else
      if( isDir(norm) then
        t
      else
        isUnc = rexMatchp("^//" norm)
        parts = parseString(norm "/")
        cur = ""
        ok = t
        cond(
          (isUnc && length(parts) >= 2
            cur = strcat("//" car(parts) "/" cadr(parts))
            parts = cddr(parts)
          )
          (rexMatchp("^/" norm)
            cur = "/"
          )
          (parts && rexMatchp("^[A-Za-z]:$" car(parts))
            cur = strcat(car(parts) "/")
            parts = cdr(parts)
          )
        )
        foreach( seg parts
          when( ok && seg != "" && seg != "."
            cur = cond(
              (cur == "" seg)
              (rexMatchp("/$" cur) strcat(cur seg))
              (t strcat(cur "/" seg))
            )
            unless( isDir(cur)
              unless( createDir(cur)
                ok = nil
              )
            )
          )
        )
        ok && isDir(norm)
      )
    )
  )
)

procedure( _abcRemoveFileSafe(filePath)
  when( stringp(filePath) && filePath != "" && isFile(filePath)
    errset(deleteFile(filePath) nil)
  )
)

procedure( _abcRemoveDirRecursive(dirPath)
  let( (norm entries entry child)
    norm = _abcStripTrailingSlash(dirPath)
    when( norm != "" && isDir(norm)
      entries = getDirFiles(norm)
      foreach( entry entries
        when( stringp(entry) && entry != "." && entry != ".."
          child = _abcJoinPath(norm entry)
          if( isDir(child) then
            _abcRemoveDirRecursive(child)
          else
            _abcRemoveFileSafe(child)
          )
        )
      )
      errset(deleteDir(norm) nil)
    )
  )
)

procedure( _abcCopyFile(srcPath dstPath)
  let( (inPort outPort line ok)
    ok = nil
    if( !(stringp(srcPath) && isFile(srcPath)) then
      nil
    else
      inPort = infile(srcPath)
      if( !inPort then
        nil
      else
        outPort = nil
        unwindProtect(
          progn(
            outPort = outfile(dstPath "w")
            when( outPort
              while( gets(line inPort)
                fprintf(outPort "%s" line)
              )
              ok = t
            )
          )
          progn(
            when( outPort close(outPort) )
            when( inPort close(inPort) )
          )
        )
        ok && isFile(dstPath)
      )
    )
  )
)

procedure( _abcBackupAndPlaceFile(srcPath dstPath)
  let( (bakPath)
    if( !isFile(srcPath) then
      nil
    else
      if( isFile(dstPath) then
        bakPath = strcat(dstPath ",1")
        _abcRemoveFileSafe(bakPath)
        unless( renameFile(dstPath bakPath)
          _abcRemoveFileSafe(dstPath)
        )
      )
      renameFile(srcPath dstPath)
    )
  )
)

procedure( _abcResolveLogPath(brdDir logBaseName @optional (fallbackDir nil))
  let( (sdlog logDir base cand)
    base = _abcStripTrailingSlash(brdDir)
    sdlog = _abcGetEnvString("ads_sdlog")
    if( sdlog then
      logDir = _abcResolvePath(sdlog base)
      _abcJoinPath(logDir logBaseName)
    else
      if( stringp(fallbackDir) && _abcTrim(fallbackDir) != "" then
        cand = _abcJoinPath(_abcStripTrailingSlash(fallbackDir) logBaseName)
        if( isFile(cand) || !isFile(_abcJoinPath(base logBaseName)) then
          cand
        else
          _abcJoinPath(base logBaseName)
        )
      else
        _abcJoinPath(base logBaseName)
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Config / UI Parsers & Natural Sorting
;-----------------------------------------------------------------------------

procedure( _abcParseInt(raw)
  let( (s)
    cond(
      (fixp(raw) raw)
      (t
        s = _abcTrim(raw)
        if( s != "" && pcreMatchp("^[+-]?[0-9]+$" s) then
          atoi(s)
        else
          nil
        )
      )
    )
  )
)

procedure( _abcParseFloat(raw)
  let( (s)
    cond(
      (numberp(raw) float(raw))
      (t
        s = _abcTrim(raw)
        if( s != "" && pcreMatchp("^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)$" s) then
          float(atof(s))
        else
          nil
        )
      )
    )
  )
)

procedure( _abcParseBool(raw defaultVal)
  let( (s)
    cond(
      (raw == t t)
      (null(raw) defaultVal)
      (t
        s = lowerCase(_abcTrim(raw))
        cond(
          (member(s '("true" "yes" "1" "t" "on")) t)
          (member(s '("false" "no" "0" "nil" "off")) nil)
          (t defaultVal)
        )
      )
    )
  )
)

procedure( _abcReplaceToken(str token replacement)
  let( (cur out pos tokLen)
    cur = if( stringp(str) then str else "" )
    out = ""
    tokLen = strlen(token)
    if( tokLen <= 0 then
      cur
    else
      pos = nindex(cur token)
      while( pos
        when( pos > 1
          out = strcat(out substring(cur 1 (pos - 1)))
        )
        out = strcat(out replacement)
        if( (pos + tokLen) <= strlen(cur) then
          cur = substring(cur (pos + tokLen) (strlen(cur) - pos - tokLen + 1))
          pos = nindex(cur token)
        else
          cur = ""
          pos = nil
        )
      )
      strcat(out cur)
    )
  )
)

procedure( _abcIsDigitChar(ch)
  stringp(ch) && strlen(ch) == 1 && member(ch '("0" "1" "2" "3" "4" "5" "6" "7" "8" "9"))
)

procedure( _abcNatLessP(a b)
  let( (sa sb na nb ia ib ca cb ja jb va vb done res cmp)
    sa = if( stringp(a) then a else "" )
    sb = if( stringp(b) then b else "" )
    na = strlen(sa)
    nb = strlen(sb)
    ia = 1
    ib = 1
    done = nil
    res = nil
    while( !done && ia <= na && ib <= nb
      ca = substring(sa ia 1)
      cb = substring(sb ib 1)
      if( _abcIsDigitChar(ca) && _abcIsDigitChar(cb) then
        ja = ia
        while( ja <= na && _abcIsDigitChar(substring(sa ja 1))
          ja++
        )
        jb = ib
        while( jb <= nb && _abcIsDigitChar(substring(sb jb 1))
          jb++
        )
        va = atoi(substring(sa ia (ja - ia)))
        vb = atoi(substring(sb ib (jb - ib)))
        if( va != vb then
          res = (va < vb)
          done = t
        else
          ia = ja
          ib = jb
        )
      else
        cmp = strcmp(ca cb)
        if( cmp != 0 then
          res = (cmp < 0)
          done = t
        else
          ia++
          ib++
        )
      )
    )
    unless( done
      cond(
        (ia <= na || ib <= nb
          res = (ia > na)
        )
        (t
          res = (strcmp(sa sb) < 0)
        )
      )
    )
    res
  )
)

procedure( _abcSortNat(strList)
  let( (copied)
    copied = copy(strList)
    if( length(copied) <= 1 then
      copied
    else
      sort(copied '_abcNatLessP)
    )
  )
)

;-----------------------------------------------------------------------------
; Option A Naming, Validation, Escaping, and Output-Dir Execution Context
;-----------------------------------------------------------------------------

procedure( _abcGetDesignName()
  let( (name drawing parts)
    name = _abcTrim(axlCurrentDesign())
    when( name == ""
      drawing = axlGetDrawingName()
      when( stringp(drawing) && drawing != ""
        parts = axlDMFileParts(drawing)
        when( parts && cadr(parts) && stringp(cadr(parts))
          name = _abcTrim(cadr(parts))
        )
      )
    )
    if( name != "" then name else "design" )
  )
)

procedure( _abcGetArtworkPrefix(design)
  let( (raw clean)
    raw = (and design design->prop design->prop->ARTWORK_PREFIX)
    if( stringp(raw) then
      clean = _abcTrim(raw)
      if( clean != "" then clean else nil)
    else
      nil
    )
  )
)

procedure( _abcNormalizeBaseStem(rawStem)
  let( (s n)
    s = _abcTrim(rawStem)
    n = strlen(s)
    while( n > 0 && member(substring(s n 1) '("_" "-"))
      s = if( n > 1 then substring(s 1 (n - 1)) else "" )
      n = strlen(s)
    )
    s = _abcTrim(s)
    if( s != "" then s else nil)
  )
)

procedure( _abcValidateStem(stem @key (allowDot t) (allowPercent t))
  let( (s)
    s = if( stringp(stem) then _abcTrim(stem) else "" )
    cond(
      (s == ""
        list(nil "Filename stem cannot be empty.")
      )
      (s == "." || s == ".."
        list(nil "Filename stem cannot be '.' or '..'.")
      )
      (pcreMatchp("[\\x01-\\x1f\\x7f]" s)
        list(nil "Filename stem cannot contain control characters.")
      )
      (nindex(s "\"") || nindex(s "/") || nindex(s "\\") || nindex(s ":") ||
       nindex(s "*") || nindex(s "?") || nindex(s "<") || nindex(s ">") || nindex(s "|")
        list(nil sprintf(nil "Filename stem contains illegal character(s) (\" / \\ : * ? < > |): %s" s))
      )
      (!allowDot && nindex(s ".")
        list(nil sprintf(nil "Filename stem cannot contain '.': %s" s))
      )
      (!allowPercent && nindex(s "%")
        list(nil sprintf(nil "Filename stem cannot contain '%%': %s" s))
      )
      (t list(t nil))
    )
  )
)

procedure( _abcValidateOutputDir(dirPath)
  let( (s rest)
    s = _abcTrim(dirPath)
    if( s == "" then
      list(t nil)
    else
      cond(
        (pcreMatchp("[\\x01-\\x1f\\x7f]" s)
          list(nil "Output directory path cannot contain control characters.")
        )
        (nindex(s "\"") || nindex(s "*") || nindex(s "?") || nindex(s "<") || nindex(s ">") || nindex(s "|")
          list(nil sprintf(nil "Output directory path contains illegal character(s): %s" s))
        )
        (t
          rest = if( pcreMatchp("^[A-Za-z]:" s) && strlen(s) >= 2 then
            substring(s 3 (strlen(s) - 2))
          else
            s
          )
          if( nindex(rest ":") then
            list(nil sprintf(nil "Output directory path contains invalid ':': %s" s))
          else
            list(t nil)
          )
        )
      )
    )
  )
)

procedure( _abcResolveBaseStem(explicitPrefix design)
  let( (cleanExp artPfx raw norm)
    cleanExp = _abcTrim(explicitPrefix)
    if( cleanExp != "" then
      _abcNormalizeBaseStem(cleanExp)
    else
      artPfx = _abcGetArtworkPrefix(design)
      raw = if( artPfx then artPfx else _abcGetDesignName() )
      norm = _abcNormalizeBaseStem(raw)
      if( norm then
        norm
      else
        if( artPfx then
          norm = _abcNormalizeBaseStem(_abcGetDesignName())
          if( norm then norm else "design" )
        else
          "design"
        )
      )
    )
  )
)

procedure( _abcEscapePercent(str)
  let( (s n i ch parts)
    s = if( stringp(str) then str else "" )
    if( !nindex(s "%") then
      s
    else
      n = strlen(s)
      i = 1
      parts = nil
      while( i <= n
        ch = substring(s i 1)
        parts = cons(if( ch == "%" then "%%" else ch ) parts)
        i++
      )
      buildString(reverse(parts) "")
    )
  )
)

procedure( _abcEscapePcre(str)
  let( (s n i ch parts)
    s = if( stringp(str) then str else "" )
    n = strlen(s)
    i = 1
    parts = nil
    while( i <= n
      ch = substring(s i 1)
      if( member(ch '("\\" "^" "$" "." "|" "?" "*" "+" "(" ")" "[" "]" "{" "}")) then
        parts = cons(strcat("\\" ch) parts)
      else
        parts = cons(ch parts)
      )
      i++
    )
    buildString(reverse(parts) "")
  )
)

procedure( _abcFindExistingPcbenvEnv(oldHome)
  let( (cand localEnv)
    cand = nil
    when( stringp(oldHome) && _abcTrim(oldHome) != ""
      cand = _abcJoinPath(_abcStripTrailingSlash(oldHome) "pcbenv/env")
      unless( isFile(cand)
        cand = nil
      )
    )
    unless( cand
      localEnv = _abcGetEnvString("localenv")
      when( localEnv
        cand = _abcJoinPath(localEnv "env")
        unless( isFile(cand)
          cand = nil
        )
      )
    )
    cand
  )
)

procedure( _abcRunInOutputDir(brdDir outDir thunkFn)
  let( (normBrd normOut tempBase tmpHome tmpPcbenv envPath oldHome oldCwd
        oldEnvFile envPort envOk)
    normBrd = _abcStripTrailingSlash(brdDir)
    normOut = _abcStripTrailingSlash(outDir)
    if( !_abcEnsureDir(normOut) then
      axlMsgPut("AB-Consult Error: could not create output directory %s." normOut)
      nil
    else
      tempBase = _abcTrim(getShellEnvVar("TEMP"))
      when( tempBase == ""
        tempBase = _abcTrim(getShellEnvVar("TMP"))
      )
      when( tempBase == "" && isCallable('axlTempDirectory)
        tempBase = _abcTrim(axlTempDirectory())
      )
      when( tempBase == ""
        tempBase = normBrd
      )
      tempBase = _abcStripTrailingSlash(tempBase)

      _abcTmpSeq++
      tmpHome = _abcJoinPath(tempBase sprintf(nil "abc_home_%s_%d" symbolToString(gensym('h)) _abcTmpSeq))
      while( isDir(tmpHome)
        _abcTmpSeq++
        tmpHome = _abcJoinPath(tempBase sprintf(nil "abc_home_%s_%d" symbolToString(gensym('h)) _abcTmpSeq))
      )
      tmpPcbenv = _abcJoinPath(tmpHome "pcbenv")
      if( !_abcEnsureDir(tmpPcbenv) then
        axlMsgPut("AB-Consult Error: could not create temporary pcbenv directory %s." tmpPcbenv)
        nil
      else
        oldHome = getShellEnvVar("HOME")
        oldCwd = getWorkingDir()
        oldEnvFile = _abcFindExistingPcbenvEnv(oldHome)
        envPath = _abcJoinPath(tmpPcbenv "env")
        envOk = nil
        envPort = outfile(envPath "w")
        when( envPort
          unwindProtect(
            progn(
              fprintf(envPort "source $TELENV\n")
              when( oldEnvFile
                fprintf(envPort "source \"%s\"\n" oldEnvFile)
              )
              fprintf(envPort "unset ads_sdart\n")
              envOk = t
            )
            close(envPort)
          )
        )
        if( !envOk then
          _abcRemoveDirRecursive(tmpHome)
          axlMsgPut("AB-Consult Error: failed to write temporary env file %s." envPath)
          nil
        else
          unwindProtect(
            progn(
              setShellEnvVar("HOME" tmpHome)
              changeWorkingDir(normOut)
              funcall(thunkFn)
            )
            progn(
              when( stringp(oldCwd) && oldCwd != "" && isDir(oldCwd)
                changeWorkingDir(oldCwd)
              )
              if( stringp(oldHome) then
                setShellEnvVar("HOME" oldHome)
              else
                setShellEnvVar("HOME" "")
              )
              _abcRemoveDirRecursive(tmpHome)
            )
          )
        )
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Shared Board / Layer / Visibility / Find-Filter Helpers
;-----------------------------------------------------------------------------

procedure( _abcGetEtchLayers()
  let( (grp layers)
    grp = axlGetParam("paramLayerGroup:ETCH")
    layers = if( grp && grp->groupMembers then grp->groupMembers else axlSubclassRoute() )
    if( layers then layers else nil )
  )
)

procedure( _abcGetZCtrlSubclasses()
  let( (grp out layer upper)
    grp = axlGetParam("paramLayerGroup:MANUFACTURING")
    out = nil
    when( grp && grp->groupMembers
      foreach( layer grp->groupMembers
        when( stringp(layer)
          upper = upperCase(layer)
          when( strlen(upper) >= 7 && substring(upper 1 7) == "Z-CTRL_"
            out = cons(layer out)
          )
        )
      )
    )
    _abcSortNat(reverse(out))
  )
)

procedure( _abcSanitizeVisList(savedVis)
  let( (out clsEntry clsName visVal subInfo keptSub subEntry firstVis allSame newVis)
    out = nil
    foreach( clsEntry savedVis
      clsName = clsEntry->class
      visVal  = clsEntry->visible
      subInfo = clsEntry->subclassinfo
      if( subInfo && listp(subInfo) then
        keptSub = nil
        foreach( subEntry subInfo
          when( stringp(car(subEntry)) && axlIsLayer(strcat(clsName "/" car(subEntry)))
            keptSub = cons(list(car(subEntry) cadr(subEntry)) keptSub)
          )
        )
        keptSub = reverse(keptSub)
        if( null(keptSub) then
          newVis = nil
        else
          firstVis = cadr(car(keptSub))
          allSame = t
          foreach( subEntry keptSub
            when( cadr(subEntry) != firstVis
              allSame = nil
            )
          )
          newVis = if( allSame then firstVis else -1 )
        )
        out = cons(list(nil 'class clsName 'visible newVis 'subclassinfo keptSub) out)
      else
        out = cons(list(nil 'class clsName 'visible visVal 'subclassinfo nil) out)
      )
    )
    reverse(out)
  )
)

procedure( _abcWithSavedState(thunkFn)
  let( (savedVis savedEnabled savedOnButtons)
    savedVis = axlVisibleGet()
    savedEnabled = axlGetFindFilter(nil)
    savedOnButtons = axlGetFindFilter(t)
    unwindProtect(
      funcall(thunkFn)
      progn(
        axlClearSelSet()
        axlSetFindFilter(
          ?enabled (if savedEnabled then cons("NOALL" savedEnabled) else '("NOALL"))
          ?onButtons (if savedOnButtons then cons("NOALL" savedOnButtons) else '("NOALL"))
        )
        when( savedVis
          axlVisibleSet(_abcSanitizeVisList(savedVis))
        )
        axlVisibleUpdate(t)
      )
    )
  )
)

;-----------------------------------------------------------------------------
; CLI @rest args Parser
;-----------------------------------------------------------------------------

procedure( _abcIsBatchModeArg(arg)
  let( (s)
    cond(
      (arg == t t)
      (stringp(arg)
        s = lowerCase(_abcTrim(arg))
        if( member(s '("batch" "-batch" "t" "nogui" "true")) then t else nil )
      )
      (t nil)
    )
  )
)

procedure( _abcParseCliArgs(args)
  let( (modeArg rest rawOut rawPfx hasOut outDir hasPfx pfx errMsg)
    cond(
      (null(args)
        list(nil 'ok t 'interactive t 'hasOutputDir nil 'outputDir nil 'hasPrefix nil 'prefix nil 'errMsg nil)
      )
      (t
        modeArg = car(args)
        if( !_abcIsBatchModeArg(modeArg) then
          errMsg = sprintf(nil "Unknown argument %L (use no args for interactive UI, or 'batch [<outputDir> [<prefix>]]')." modeArg)
          list(nil 'ok nil 'interactive nil 'hasOutputDir nil 'outputDir nil 'hasPrefix nil 'prefix nil 'errMsg errMsg)
        else
          rest = cdr(args)
          if( length(rest) > 2 then
            errMsg = sprintf(nil "Too many arguments (%d given; expected batch [<outputDir> [<prefix>]])." length(rest))
            list(nil 'ok nil 'interactive nil 'hasOutputDir nil 'outputDir nil 'hasPrefix nil 'prefix nil 'errMsg errMsg)
          else
            hasOut = nil
            outDir = nil
            when( rest
              rawOut = car(rest)
              when( rawOut != nil
                outDir = _abcTrim(rawOut)
                unless( outDir == "-"
                  hasOut = t
                )
                when( outDir == "-"
                  outDir = nil
                )
              )
            )
            hasPfx = nil
            pfx = nil
            when( cdr(rest)
              rawPfx = cadr(rest)
              when( rawPfx != nil
                pfx = _abcTrim(rawPfx)
                unless( pfx == "-"
                  hasPfx = t
                )
                when( pfx == "-"
                  pfx = nil
                )
              )
            )
            list(nil 'ok t 'interactive nil 'hasOutputDir hasOut 'outputDir outDir 'hasPrefix hasPfx 'prefix pfx 'errMsg nil)
          )
        )
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Structured Last-Run Diagnostics Registry
;-----------------------------------------------------------------------------

procedure( _abcNormalizeToolKey(toolKey)
  lowerCase(_abcTrim(toolKey))
)

procedure( _abcResetLastResult(toolKey)
  let( (key)
    key = _abcNormalizeToolKey(toolKey)
    _abcLastResults[key] = list(nil
      'tool key
      'ok nil
      'status "error"
      'outputDir nil
      'stem nil
      'generatedFiles nil
      'warnings nil
      'errors nil
      'details nil
    )
    t
  )
)

procedure( _abcRecordLastResult(toolKey ok @key (outputDir nil) (stem nil) (generatedFiles nil)
                                       (warnings nil) (errors nil) (details nil))
  let( (key okBool status rec)
    key = _abcNormalizeToolKey(toolKey)
    okBool = if( ok then t else nil )
    status = cond(
      (!okBool "error")
      (warnings "warn")
      (t "ok")
    )
    rec = list(nil
      'tool key
      'ok okBool
      'status status
      'outputDir outputDir
      'stem stem
      'generatedFiles generatedFiles
      'warnings warnings
      'errors errors
      'details details
    )
    _abcLastResults[key] = rec
    okBool
  )
)

procedure( abcGetLastResult(toolKey)
  let( (key)
    key = _abcNormalizeToolKey(toolKey)
    _abcLastResults[key]
  )
)

;-----------------------------------------------------------------------------
; Relative Output Directory & In-.brd Settings Storage (ABC_SETTINGS)
;-----------------------------------------------------------------------------

_abcSettingsAttachmentId = "ABC_SETTINGS"
_abcSettingsRevision = 1

procedure( _abcSplitNormPath(absPath)
  let( (norm drive rest parts out seg)
    norm = _abcStripTrailingSlash(absPath)
    drive = ""
    rest = norm
    cond(
      (pcreMatchp("^[A-Za-z]:" norm)
        drive = upperCase(substring(norm 1 2))
        rest = if( strlen(norm) > 2 then substring(norm 3 (strlen(norm) - 2)) else "" )
      )
      (pcreMatchp("^//" norm)
        drive = "//"
        rest = substring(norm 3 (strlen(norm) - 2))
      )
      (pcreMatchp("^/" norm)
        drive = "/"
        rest = if( strlen(norm) > 1 then substring(norm 2 (strlen(norm) - 1)) else "" )
      )
    )
    parts = parseString(rest "/")
    out = nil
    foreach( seg parts
      cond(
        (seg == "" || seg == "." nil)
        (seg == ".."
          when( out && car(out) != ".."
            out = cdr(out)
          )
        )
        (t
          out = cons(seg out)
        )
      )
    )
    list(drive reverse(out))
  )
)

procedure( _abcToRelativeOutputDir(dirPath @optional (brdDir nil))
  let( (base clean absTarget baseSplit tgtSplit baseDrive tgtDrive
        baseSegs tgtSegs common ups i relParts)
    base = if( stringp(brdDir) && _abcTrim(brdDir) != "" then
      _abcStripTrailingSlash(brdDir)
    else
      _abcGetBrdDir()
    )
    clean = _abcTrim(dirPath)
    if( clean == "" then
      "output"
    else
      absTarget = _abcResolvePath(clean base)
      baseSplit = _abcSplitNormPath(base)
      tgtSplit = _abcSplitNormPath(absTarget)
      baseDrive = car(baseSplit)
      tgtDrive = car(tgtSplit)
      if( baseDrive != tgtDrive then
        absTarget
      else
        baseSegs = cadr(baseSplit)
        tgtSegs = cadr(tgtSplit)
        while( baseSegs && tgtSegs && lowerCase(car(baseSegs)) == lowerCase(car(tgtSegs))
          baseSegs = cdr(baseSegs)
          tgtSegs = cdr(tgtSegs)
        )
        relParts = nil
        for( i 1 length(baseSegs)
          relParts = cons(".." relParts)
        )
        foreach( common tgtSegs
          relParts = cons(common relParts)
        )
        relParts = reverse(relParts)
        if( null(relParts) then
          "."
        else
          buildString(relParts "/")
        )
      )
    )
  )
)

procedure( _abcParseSettingsString(rawStr)
  let( (tbl lines curSec line trimmed eqPos k v secTbl)
    tbl = makeTable("abcSettings" nil)
    when( stringp(rawStr) && rawStr != ""
      lines = parseString(rawStr "\r\n")
      curSec = nil
      foreach( line lines
        trimmed = _abcTrim(line)
        when( trimmed != "" && !pcreMatchp("^[#;]" trimmed)
          if( pcreMatchp("^\\[(.+)\\]$" trimmed) then
            curSec = lowerCase(_abcTrim(substring(trimmed 2 (strlen(trimmed) - 2))))
            when( curSec != "" && !tbl[curSec]
              tbl[curSec] = makeTable(curSec nil)
            )
          else
            eqPos = nindex(trimmed "=")
            when( curSec && curSec != "" && eqPos && eqPos > 1
              k = lowerCase(_abcTrim(substring(trimmed 1 (eqPos - 1))))
              v = if( eqPos < strlen(trimmed) then
                _abcTrim(substring(trimmed (eqPos + 1) (strlen(trimmed) - eqPos)))
              else
                ""
              )
              when( k != ""
                secTbl = tbl[curSec]
                unless( secTbl
                  secTbl = makeTable(curSec nil)
                  tbl[curSec] = secTbl
                )
                secTbl[k] = v
              )
            )
          )
        )
      )
    )
    tbl
  )
)

procedure( _abcSerializeSettings(tbl)
  let( (secNames orderedSecs lines sec secTbl keys k v)
    secNames = nil
    when( tablep(tbl)
      foreach( sec tbl
        when( stringp(sec) && tablep(tbl[sec]) && length(tbl[sec]) > 0
          secNames = cons(sec secNames)
        )
      )
    )
    secNames = _abcSortNat(secNames)
    orderedSecs = if( member("package" secNames) then
      cons("package" remove("package" secNames))
    else
      secNames
    )
    lines = nil
    foreach( sec orderedSecs
      when( lines
        lines = cons("" lines)
      )
      lines = cons(sprintf(nil "[%s]" sec) lines)
      secTbl = tbl[sec]
      keys = nil
      foreach( k secTbl
        when( stringp(k)
          keys = cons(k keys)
        )
      )
      keys = _abcSortNat(keys)
      foreach( k keys
        v = secTbl[k]
        lines = cons(sprintf(nil "%s=%s" k if( stringp(v) then v else "" )) lines)
      )
    )
    if( lines then
      strcat(buildString(reverse(lines) "\n") "\n")
    else
      ""
    )
  )
)

procedure( _abcLoadAllSettings()
  let( (att)
    if( !axlDBGetDesign() then
      makeTable("abcSettings" nil)
    else
      att = errset(axlGetAttachment(_abcSettingsAttachmentId 'string) nil)
      att = if( att then car(att) else nil )
      if( att && stringp(att->data) then
        _abcParseSettingsString(att->data)
      else
        makeTable("abcSettings" nil)
      )
    )
  )
)

procedure( _abcSaveAllSettings(tbl)
  let( (dataStr existing res)
    if( !axlDBGetDesign() then
      nil
    else
      dataStr = _abcSerializeSettings(tbl)
      existing = errset(axlGetAttachment(_abcSettingsAttachmentId 'string) nil)
      when( existing && car(existing)
        axlDeleteAttachment(_abcSettingsAttachmentId)
      )
      res = axlCreateAttachment(_abcSettingsAttachmentId nil _abcSettingsRevision 'string dataStr)
      if( res then t else nil )
    )
  )
)

procedure( _abcHasSetting(section key)
  let( (tbl sec k secTbl found)
    tbl = _abcLoadAllSettings()
    sec = lowerCase(_abcTrim(section))
    k = lowerCase(_abcTrim(key))
    secTbl = tbl[sec]
    found = nil
    when( tablep(secTbl)
      foreach( sk secTbl
        when( sk == k
          found = t
        )
      )
    )
    found
  )
)

procedure( _abcGetSetting(section key @optional (defaultVal nil))
  let( (tbl sec k secTbl found val)
    tbl = _abcLoadAllSettings()
    sec = lowerCase(_abcTrim(section))
    k = lowerCase(_abcTrim(key))
    secTbl = tbl[sec]
    found = nil
    val = defaultVal
    when( tablep(secTbl)
      foreach( sk secTbl
        when( sk == k
          found = t
          val = secTbl[sk]
        )
      )
    )
    if( found then val else defaultVal )
  )
)

procedure( _abcGetBoolSetting(section key defaultVal)
  if( _abcHasSetting(section key) then
    _abcParseBool(_abcGetSetting(section key "") defaultVal)
  else
    defaultVal
  )
)

procedure( _abcGetIntSetting(section key defaultVal)
  let( (parsed)
    if( _abcHasSetting(section key) then
      parsed = _abcParseInt(_abcGetSetting(section key ""))
      if( fixp(parsed) then parsed else defaultVal )
    else
      defaultVal
    )
  )
)

procedure( _abcGetFloatSetting(section key defaultVal)
  let( (parsed)
    if( _abcHasSetting(section key) then
      parsed = _abcParseFloat(_abcGetSetting(section key ""))
      if( numberp(parsed) then parsed else defaultVal )
    else
      defaultVal
    )
  )
)

procedure( _abcSettingValToStr(val)
  cond(
    (val == t "t")
    (null(val) "nil")
    (stringp(val) _abcTrim(val))
    (fixp(val) sprintf(nil "%d" val))
    (floatp(val) sprintf(nil "%g" val))
    (symbolp(val) symbolToString(val))
    (t _abcTrim(sprintf(nil "%L" val)))
  )
)

procedure( _abcSetSectionSettings(section kvAlist)
  let( (tbl sec secTbl pair k v)
    tbl = _abcLoadAllSettings()
    sec = lowerCase(_abcTrim(section))
    secTbl = tbl[sec]
    unless( tablep(secTbl)
      secTbl = makeTable(sec nil)
      tbl[sec] = secTbl
    )
    foreach( pair kvAlist
      when( pairp(pair)
        k = lowerCase(_abcTrim(car(pair)))
        v = _abcSettingValToStr(cadr(pair))
        when( k != ""
          secTbl[k] = v
        )
      )
    )
    _abcSaveAllSettings(tbl)
  )
)

procedure( _abcResolveToolPrefix(explicitPrefix toolSection isPcba design @key (emptyFallback nil))
  let( (clean pkgKey savedVal)
    pkgKey = if( isPcba then "pcba_sn" else "pcb_sn" )
    cond(
      (stringp(explicitPrefix)
        clean = _abcTrim(explicitPrefix)
        if( clean == "" then
          emptyFallback
        else
          _abcNormalizeBaseStem(clean)
        )
      )
      (_abcHasSetting(toolSection "prefix")
        savedVal = _abcTrim(_abcGetSetting(toolSection "prefix" ""))
        if( savedVal == "" then
          emptyFallback
        else
          _abcNormalizeBaseStem(savedVal)
        )
      )
      (_abcHasSetting("package" pkgKey)
        savedVal = _abcTrim(_abcGetSetting("package" pkgKey ""))
        if( savedVal == "" then
          emptyFallback
        else
          _abcNormalizeBaseStem(savedVal)
        )
      )
      (t
        _abcResolveBaseStem(nil design)
      )
    )
  )
)

procedure( _abcGetUiInitialPrefix(toolSection isPcba design)
  let( (pkgKey artPfx norm)
    pkgKey = if( isPcba then "pcba_sn" else "pcb_sn" )
    cond(
      (_abcHasSetting(toolSection "prefix")
        _abcTrim(_abcGetSetting(toolSection "prefix" ""))
      )
      (_abcHasSetting("package" pkgKey)
        _abcTrim(_abcGetSetting("package" pkgKey ""))
      )
      (t
        artPfx = _abcGetArtworkPrefix(design)
        if( artPfx then
          norm = _abcNormalizeBaseStem(artPfx)
          if( norm then norm else "" )
        else
          ""
        )
      )
    )
  )
)

procedure( _abcResolveToolOutputDir(explicitOutputDir toolSection @optional (brdDir nil))
  let( (clean)
    clean = _abcTrim(explicitOutputDir)
    if( clean != "" then
      _abcResolveOutputDir(clean brdDir)
    else
      if( _abcHasSetting(toolSection "output_dir") then
        _abcResolveOutputDir(_abcGetSetting(toolSection "output_dir" "") brdDir)
      else
        _abcResolveOutputDir(nil brdDir)
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Developer Utilities (Print / Reset ABC_SETTINGS)
;-----------------------------------------------------------------------------

procedure( abcPrintSettingsRun(@key (interactive nil))
  let( (att dataStr lines line tmpFile p)
    if( !axlDBGetDesign() then
      axlMsgPut("AB-Consult Error: no active design open.")
      nil
    else
      att = errset(axlGetAttachment(_abcSettingsAttachmentId 'string) nil)
      att = if( att then car(att) else nil )
      if( !att || !stringp(att->data) || _abcTrim(att->data) == "" then
        axlMsgPut("AB-Consult: no '%s' attachment stored in this board (using defaults)." _abcSettingsAttachmentId)
        when( interactive
          axlUIConfirm(sprintf(nil "No '%s' settings are stored in this board yet.\nTools will use their built-in defaults." _abcSettingsAttachmentId))
        )
        t
      else
        dataStr = att->data
        axlMsgPut("AB-Consult: === %s (rev %L) ===" _abcSettingsAttachmentId att->revision)
        lines = parseString(dataStr "\r\n")
        foreach( line lines
          axlMsgPut("  %s" line)
        )
        axlMsgPut("AB-Consult: === End %s ===" _abcSettingsAttachmentId)
        when( interactive
          _abcTmpSeq++
          tmpFile = _abcJoinPath(
            if( stringp(getShellEnvVar("TEMP")) && _abcTrim(getShellEnvVar("TEMP")) != "" then
              getShellEnvVar("TEMP")
            else
              _abcGetBrdDir()
            )
            sprintf(nil "abc_settings_view_%d.txt" _abcTmpSeq)
          )
          p = outfile(tmpFile "w")
          when( p
            unwindProtect(
              progn(
                fprintf(p "AB-Consult In-Board Settings (%s, rev %L)\n" _abcSettingsAttachmentId att->revision)
                fprintf(p "============================================================\n\n")
                fprintf(p "%s" dataStr)
              )
              close(p)
            )
            axlUIViewFileCreate(tmpFile "AB-Consult Settings (ABC_SETTINGS)" t)
          )
        )
        t
      )
    )
  )
)

procedure( abcPrintSettingsCmd(@rest args)
  let( (interactive)
    interactive = null(args)
    abcPrintSettingsRun(?interactive interactive)
  )
)

procedure( abcResetSettingsRun(@key (interactive nil))
  let( (confirmOk existing)
    if( !axlDBGetDesign() then
      axlMsgPut("AB-Consult Error: no active design open.")
      nil
    else
      existing = errset(axlGetAttachment(_abcSettingsAttachmentId 'string) nil)
      if( !(existing && car(existing)) then
        axlMsgPut("AB-Consult: '%s' attachment is not present (already at defaults)." _abcSettingsAttachmentId)
        when( interactive
          axlUIConfirm(sprintf(nil "'%s' is not stored in this board (already at defaults)." _abcSettingsAttachmentId))
        )
        t
      else
        confirmOk = t
        when( interactive
          confirmOk = axlUIYesNo(
            sprintf(nil "Reset all AB-Consult settings ('%s') stored in this board back to defaults?\n\n(Remember to save the .brd file to persist this change.)" _abcSettingsAttachmentId)
            "AB-Consult - Reset Settings"
          )
        )
        if( confirmOk then
          axlDeleteAttachment(_abcSettingsAttachmentId)
          axlMsgPut("AB-Consult: deleted '%s' attachment (settings reset to defaults in memory)." _abcSettingsAttachmentId)
          t
        else
          axlMsgPut("AB-Consult: reset settings cancelled.")
          nil
        )
      )
    )
  )
)

procedure( abcResetSettingsCmd(@rest args)
  let( (interactive)
    interactive = null(args)
    abcResetSettingsRun(?interactive interactive)
  )
)

axlCmdRegister("abc_print_settings" 'abcPrintSettingsCmd ?cmdType "general")
axlCmdRegister("abc_reset_settings" 'abcResetSettingsCmd ?cmdType "general")
