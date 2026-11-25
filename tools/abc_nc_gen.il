;=============================================================================
; AB-Consult - Drill / Route Generator Tool for Cadence PCB Editor 23.1
; Writes standardized metric Enhanced Excellon nc_param.txt settings and
; invokes nctape (NC Drill) and ncroute (NC Route).
;=============================================================================

;-----------------------------------------------------------------------------
; Inline Form Definition (finline.il rules)
; Rules (Cadence SPB 23.1 finline.il):
;   - Every non-blank line must contain a tab character
;   - Escape double quotes with \"
;   - Escape or avoid parentheses ()
;-----------------------------------------------------------------------------

_abcNcMainFormDefn = '("
	FILE_TYPE=FORM_DEFN VERSION=2
	FORM
	FIXED
	PORT 62 32
	HEADER \"AB-Consult - Drill / Route Generator\"

	TILE

	GROUP \"Output Options\"
	FLOC 2 1
	FSIZE 58 11
	ENDGROUP

	TEXT \"Prefix:\"
	FLOC 4 3
	ENDTEXT

	FIELD prefix
	FLOC 20 3
	STRFILLIN 36 128
	ENDFIELD

	TEXT \"Output Directory:\"
	FLOC 4 5
	ENDTEXT

	FIELD output_dir
	FLOC 20 5
	STRFILLIN 25 512
	ENDFIELD

	FIELD browse_btn
	FLOC 48 5
	MENUBUTTON \"Browse...\" 10 3
	ENDFIELD

	TEXT \"Excellon Format:\"
	FLOC 4 7
	ENDTEXT

	TEXT \"Int:\"
	FLOC 22 7
	ENDTEXT

	FIELD fmt_int
	FLOC 27 7
	INTFILLIN 3 1
	MIN 1
	MAX 9
	ENDFIELD

	TEXT \".\"
	FLOC 33 7
	ENDTEXT

	FIELD fmt_dec
	FLOC 36 7
	INTFILLIN 3 1
	MIN 1
	MAX 9
	ENDFIELD

	FIELD run_drill
	FLOC 4 9
	CHECKLIST \"Generate NC Drill\"
	ENDFIELD

	FIELD run_route
	FLOC 30 9
	CHECKLIST \"Generate NC Route\"
	ENDFIELD

	GROUP \"Applied NC Settings - Fixed\"
	FLOC 2 13
	FSIZE 58 12
	ENDGROUP

	TEXT \"Units: Metric | Mode: Enhanced Excellon | Coords: Absolute\"
	FLOC 4 15
	ENDTEXT

	TEXT \"Offset: 0,0 | Zero Suppression: None | Equal Coords: Off\"
	FLOC 4 17
	ENDTEXT

	TEXT \"Header: None | Leader: 12 | Code: ASCII | Sequence: Increasing\"
	FLOC 4 19
	ENDTEXT

	TEXT \"Auto Tool + Drill List | Repeat Codes | Optimize | Layer Pair\"
	FLOC 4 21
	ENDTEXT

	TEXT \"Separate Plated/Non-Plated Drill & Route | No Back/Counterdrill\"
	FLOC 4 23
	ENDTEXT

	FIELD cancel_btn
	FLOC 10 27
	MENUBUTTON \"Cancel\" 12 3
	ENDFIELD

	FIELD save_btn
	FLOC 25 27
	MENUBUTTON \"Save\" 12 3
	ENDFIELD

	FIELD save_run_btn
	FLOC 40 27
	MENUBUTTON \"Save && Run\" 14 3
	ENDFIELD

	ENDTILE
	ENDFORM
")

;-----------------------------------------------------------------------------
; NC Environment & Slot Detection Helpers
;-----------------------------------------------------------------------------

procedure( _abcNcGetDrillExt()
  let( (ext)
    ext = _abcGetEnvString("ext_drill")
    if( ext then
      when( strlen(ext) >= 1 && substring(ext 1 1) == "."
        ext = substring(ext 2 (strlen(ext) - 1))
      )
      if( ext != "" then ext else "drl" )
    else
      "drl"
    )
  )
)

procedure( _abcNcPinOrViaHasSlot(padObj)
  let( (pdef ht)
    pdef = (and padObj padObj->definition)
    ht = (and pdef pdef->holeType)
    when( !ht && pdef && pdef->definition
      ht = pdef->definition->holeType
    )
    (stringp(ht) && pcreMatchp("slot" lowerCase(ht)))
  )
)

procedure( _abcNcBoardHasSlotsOrRoutePaths(design)
  let( (hasSlot comp sym pin via routeObjs)
    hasSlot = nil
    when( design
      ; Check placed component pins for slot holes
      when( design->components
        foreach( comp design->components
          unless( hasSlot
            sym = comp->symbol
            when( sym && sym->pins
              foreach( pin sym->pins
                unless( hasSlot
                  when( _abcNcPinOrViaHasSlot(pin)
                    hasSlot = t
                  )
                )
              )
            )
          )
        )
      )
      ; Check standalone symbols (e.g. mechanical slots)
      when( !hasSlot && design->symbols
        foreach( sym design->symbols
          unless( hasSlot
            when( sym && sym->pins
              foreach( pin sym->pins
                unless( hasSlot
                  when( _abcNcPinOrViaHasSlot(pin)
                    hasSlot = t
                  )
                )
              )
            )
          )
        )
      )
      ; Check vias
      when( !hasSlot && design->vias
        foreach( via design->vias
          unless( hasSlot
            when( _abcNcPinOrViaHasSlot(via)
              hasSlot = t
            )
          )
        )
      )
    )
    ; Check BOARD GEOMETRY/NCROUTE_PATH
    when( !hasSlot && axlIsLayer("BOARD GEOMETRY/NCROUTE_PATH")
      routeObjs = _abcWithSavedState(
        lambda( ()
          let( (objs o)
            axlClearSelSet()
            axlSetFindFilter(
              ?enabled '("NOALL" "LINES" "SHAPES" "FIGURES" "CLINES")
              ?onButtons '("LINES" "SHAPES" "FIGURES" "CLINES")
            )
            axlVisibleDesign(nil)
            axlVisibleLayer("BOARD GEOMETRY/NCROUTE_PATH" t)
            axlAddSelectAll()
            objs = setof(o axlGetSelSet() (null(o->layer) || upperCase(o->layer) == "BOARD GEOMETRY/NCROUTE_PATH"))
            objs
          )
        )
      )
      when( routeObjs
        hasSlot = t
      )
    )
    hasSlot
  )
)

;-----------------------------------------------------------------------------
; NC Parameters (nc_param.txt) Reader & Writer
;-----------------------------------------------------------------------------

procedure( _abcNcLegendKeys()
  '("TOLERANCE_DRILL" "TOLERANCE_TRAVEL" "TOOL_SIZE" "ROTATION" "NON_STANDARD"
    "TOTAL_DRILL" "SEPARATE_SLOT" "SUPPRESS_TOLERANCE" "SUPPRESS_TOOLSIZE"
    "SUPPRESS_ROTATION")
)

procedure( _abcNcReadLegendParams(candidatePaths legendKeys)
  let( (tbl k p found port line trimmed toks key val)
    tbl = makeTable("abcNcLegend" "NO")
    foreach( k legendKeys
      tbl[k] = "NO"
    )
    found = nil
    foreach( p candidatePaths
      when( !found && isFile(p)
        found = t
        port = infile(p)
        when( port
          unwindProtect(
            while( gets(line port)
              trimmed = _abcTrim(line)
              when( trimmed != ""
                toks = parseString(trimmed " \t")
                when( toks && length(toks) >= 2
                  key = upperCase(car(toks))
                  val = upperCase(_abcTrim(cadr(toks)))
                  when( member(key legendKeys) && val != ""
                    tbl[key] = val
                  )
                )
              )
            )
            when( port
              close(port)
              port = nil
            )
          )
        )
      )
    )
    tbl
  )
)

procedure( _abcNcWriteParamFile(filePath fmtInt fmtDec feedrate legendKeys legendTbl)
  let( (port ok)
    port = outfile(filePath "w")
    if( !port then
      axlMsgPut("AB-Consult NC Generator Error: could not write %s" filePath)
      nil
    else
      ok = unwindProtect(
        progn(
          fprintf(port "INTEGER-PLACES         %d\n" fmtInt)
          fprintf(port "DECIMAL-PLACES         %d\n" fmtDec)
          fprintf(port "X-OFFSET               0.000000\n")
          fprintf(port "Y-OFFSET               0.000000\n")
          fprintf(port "FEEDRATE               %d\n" feedrate)
          fprintf(port "COORDINATES            ABSOLUTE\n")
          fprintf(port "OUTPUT-UNITS           METRIC\n")
          fprintf(port "TOOL-ORDER             INCREASING\n")
          fprintf(port "REPEAT-CODES           YES\n")
          fprintf(port "SUPPRESS-LEAD-ZEROES   NO\n")
          fprintf(port "SUPPRESS-TRAIL-ZEROES  NO\n")
          fprintf(port "SUPPRESS-EQUAL         NO\n")
          fprintf(port "TOOL-SELECT            YES\n")
          fprintf(port "OPTIMIZE_DRILLING      YES\n")
          fprintf(port "ENHANCED_EXCELLON      YES\n")
          fprintf(port "HEADER                 none\n")
          fprintf(port "LEADER                 12\n")
          fprintf(port "CODE                   ASCII\n")
          fprintf(port "SEPARATE               YES\n")
          fprintf(port "SEPARATE-ROUTING       YES\n")
          fprintf(port "DRILLING               LAYER-PAIR\n")
          fprintf(port "BACKDRILL              NO\n")
          fprintf(port "CAVITY                 NO\n")
          fprintf(port "COUNTER                NO\n")
          foreach( k legendKeys
            fprintf(port "%-22s %s\n" k legendTbl[k])
          )
          t
        )
        when( port
          close(port)
          port = nil
        )
      )
      ok && isFile(filePath)
    )
  )
)

procedure( _abcNcApplyParams(outDir brdDir fmtInt fmtDec feedrate)
  let( (primaryPath brdParamPath candidates legendKeys legendTbl writeOk writtenPaths warnList)
    warnList = nil
    if( !_abcEnsureDir(outDir) then
      axlMsgPut("AB-Consult NC Generator Error: could not create directory %s for nc_param.txt" outDir)
      nil
    else
      primaryPath = _abcJoinPath(outDir "nc_param.txt")
      brdParamPath = _abcJoinPath(brdDir "nc_param.txt")
      candidates = if( primaryPath == brdParamPath then
        list(primaryPath)
      else
        list(primaryPath brdParamPath)
      )
      legendKeys = _abcNcLegendKeys()
      legendTbl = _abcNcReadLegendParams(candidates legendKeys)
      writeOk = _abcNcWriteParamFile(primaryPath fmtInt fmtDec feedrate legendKeys legendTbl)
      if( !writeOk then
        nil
      else
        writtenPaths = list(primaryPath)
        when( primaryPath != brdParamPath && isFile(brdParamPath)
          if( _abcNcWriteParamFile(brdParamPath fmtInt fmtDec feedrate legendKeys legendTbl) then
            writtenPaths = append(writtenPaths list(brdParamPath))
          else
            let( (wMsg)
              wMsg = sprintf(nil "Could not update existing secondary nc_param.txt at %s." brdParamPath)
              axlMsgPut("AB-Consult NC Generator Warning: %s" wMsg)
              warnList = cons(wMsg warnList)
            )
          )
        )
        list(writtenPaths reverse(warnList))
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Output Matching, Temp Token Rename, and Stale-File Protection Helpers
;-----------------------------------------------------------------------------

procedure( _abcNcMatchDrillName(fn stem drillExt)
  let( (escStemLower escExtLower pat)
    escExtLower = _abcEscapePcre(lowerCase(drillExt))
    if( stringp(stem) && stem != "" then
      escStemLower = _abcEscapePcre(lowerCase(stem))
      pat = strcat("^" escStemLower "-[0-9]+-[0-9]+(-[a-z0-9_]+)*\\." escExtLower "$")
      pcreMatchp(pat lowerCase(fn)) && pcreMatchp(strcat("^" _abcEscapePcre(stem) "-") fn)
    else
      pat = strcat("^[0-9]+-[0-9]+(-[a-z0-9_]+)*\\." escExtLower "$")
      pcreMatchp(pat lowerCase(fn))
    )
  )
)

procedure( _abcNcMatchRouteName(fn stem)
  let( (escStemLower pat1)
    if( stringp(stem) && stem != "" then
      escStemLower = _abcEscapePcre(lowerCase(stem))
      pat1 = strcat("^" escStemLower "_[0-9]+-[0-9]+(_[a-z0-9_-]+)?\\.rou$")
      (lowerCase(fn) == lowerCase(strcat(stem ".rou")) || pcreMatchp(pat1 lowerCase(fn))) &&
        (fn == strcat(stem ".rou") || pcreMatchp(strcat("^" _abcEscapePcre(stem) "_") fn))
    else
      pat1 = "^[0-9]+-[0-9]+(_[a-z0-9_-]+)?\\.rou$"
      (lowerCase(fn) == "route.rou" || pcreMatchp(pat1 lowerCase(fn)))
    )
  )
)

procedure( _abcNcListMatchingFiles(outDir stem drillExt runDrill runRoute)
  let( (entries fn fullPath drillFiles routeFiles toolFiles)
    entries = getDirFiles(outDir)
    drillFiles = nil
    routeFiles = nil
    toolFiles = nil
    foreach( fn entries
      when( stringp(fn) && fn != "." && fn != ".." && !pcreMatchp(",[0-9]+$" fn)
        fullPath = _abcJoinPath(outDir fn)
        when( isFile(fullPath)
          cond(
            (runDrill && _abcNcMatchDrillName(fn stem drillExt)
              drillFiles = cons(fn drillFiles)
            )
            (runRoute && _abcNcMatchRouteName(fn stem)
              routeFiles = cons(fn routeFiles)
            )
            (runDrill && fn == "nc_tools_auto.txt"
              toolFiles = cons(fn toolFiles)
            )
            (runRoute && fn == "ncroutebits_auto.txt"
              toolFiles = cons(fn toolFiles)
            )
          )
        )
      )
    )
    list(_abcSortNat(drillFiles) _abcSortNat(routeFiles) _abcSortNat(toolFiles))
  )
)

procedure( _abcNcCleanupTempDrillFiles(outDir tmpToken drillExt)
  let( (entries fn)
    when( isDir(outDir)
      entries = getDirFiles(outDir)
      foreach( fn entries
        when( stringp(fn) && pcreMatchp(strcat("^" _abcEscapePcre(tmpToken)) fn)
          _abcRemoveFileSafe(_abcJoinPath(outDir fn))
        )
      )
    )
  )
)

procedure( _abcNcRenameTempDrillFiles(outDir tmpToken stem drillExt)
  let( (entries fn escTmp escExt pat rest targetFn srcPath dstPath renamed)
    entries = getDirFiles(outDir)
    escTmp = _abcEscapePcre(lowerCase(tmpToken))
    escExt = _abcEscapePcre(lowerCase(drillExt))
    pat = strcat("^" escTmp "(-[0-9]+-[0-9]+(-[a-z0-9_]+)*\\." escExt ")$")
    renamed = nil
    foreach( fn entries
      when( stringp(fn) && !pcreMatchp(",[0-9]+$" fn) && pcreMatchp(pat lowerCase(fn))
        rest = substring(fn (strlen(tmpToken) + 1) (strlen(fn) - strlen(tmpToken)))
        targetFn = if( stringp(stem) && stem != "" then
          strcat(stem rest)
        else
          if( strlen(rest) > 1 && substring(rest 1 1) == "-" then
            substring(rest 2 (strlen(rest) - 1))
          else
            rest
          )
        )
        srcPath = _abcJoinPath(outDir fn)
        dstPath = _abcJoinPath(outDir targetFn)
        when( _abcBackupAndPlaceFile(srcPath dstPath)
          renamed = cons(targetFn renamed)
        )
      )
    )
    _abcSortNat(renamed)
  )
)

procedure( _abcNcRenameTempRouteFiles(outDir tmpToken stem)
  let( (entries fn escTmp pat rest targetFn srcPath dstPath renamed)
    entries = getDirFiles(outDir)
    escTmp = _abcEscapePcre(lowerCase(tmpToken))
    pat = strcat("^" escTmp "(\\.rou|_[0-9]+-[0-9]+(_[a-z0-9_-]+)?\\.rou)$")
    renamed = nil
    foreach( fn entries
      when( stringp(fn) && !pcreMatchp(",[0-9]+$" fn) && pcreMatchp(pat lowerCase(fn))
        rest = substring(fn (strlen(tmpToken) + 1) (strlen(fn) - strlen(tmpToken)))
        targetFn = if( stringp(stem) && stem != "" then
          strcat(stem rest)
        else
          cond(
            (lowerCase(rest) == ".rou" "route.rou")
            (strlen(rest) > 1 && substring(rest 1 1) == "_" substring(rest 2 (strlen(rest) - 1)))
            (t rest)
          )
        )
        srcPath = _abcJoinPath(outDir fn)
        dstPath = _abcJoinPath(outDir targetFn)
        when( _abcBackupAndPlaceFile(srcPath dstPath)
          renamed = cons(targetFn renamed)
        )
      )
    )
    _abcSortNat(renamed)
  )
)

procedure( _abcNcStashExistingRouteFiles(outDir stem)
  let( (entries fn fullPath stashPath stashed idx)
    stashed = nil
    idx = 0
    entries = getDirFiles(outDir)
    foreach( fn entries
      when( stringp(fn) && !pcreMatchp(",[0-9]+$" fn) && _abcNcMatchRouteName(fn stem)
        fullPath = _abcJoinPath(outDir fn)
        when( isFile(fullPath)
          idx++
          stashPath = _abcJoinPath(outDir sprintf(nil "__abc_rou_prev_%d__.tmp" idx))
          _abcRemoveFileSafe(stashPath)
          when( renameFile(fullPath stashPath)
            stashed = cons(list(fullPath stashPath) stashed)
          )
        )
      )
    )
    reverse(stashed)
  )
)

procedure( _abcNcFinalizeRouteStash(stashedTargets restoreIfMissing)
  let( (pair target stashPath bakPath)
    foreach( pair stashedTargets
      target = car(pair)
      stashPath = cadr(pair)
      when( isFile(stashPath)
        cond(
          (isFile(target)
            bakPath = strcat(target ",1")
            _abcRemoveFileSafe(bakPath)
            unless( renameFile(stashPath bakPath)
              _abcRemoveFileSafe(stashPath)
            )
          )
          (restoreIfMissing
            renameFile(stashPath target)
          )
          (t
            _abcRemoveFileSafe(stashPath)
          )
        )
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Core Drill / Route Generator Runner (Decoupled Headless + Interactive API)
;-----------------------------------------------------------------------------

procedure( abcNcGenRun(@key (formatInt 3) (formatDec 5) (prefix nil)
                            (outputDir nil) (runDrill t) (runRoute t)
                            (feedrate 1) (interactive nil))
  let( (design fmtInt fmtDec feedVal dirCheck brdDir outDir designName
        stem stemCheck paramRes paramPaths drillExt tmpNcToken
        drillCmd routeCmd rouTarget altDesign
        drillRes routeRes drillOk routeOk drillWarn routeWarn routeRan finished
        stashedRoutes renamedDrillFiles hasSlots slotlessSuccess
        drillFiles routeFiles toolFiles generatedFullPaths emptyFiles
        drillLogHint routeLogHint warnings errors warnMsg errMsg ok fn fp)

    _abcResetLastResult("nc_gen")
    warnings = nil
    errors = nil
    design = axlDBGetDesign()
    fmtInt = _abcParseInt(formatInt)
    fmtDec = _abcParseInt(formatDec)
    feedVal = _abcParseInt(feedrate)
    dirCheck = _abcValidateOutputDir(outputDir)

    errMsg = cond(
      (!design
        "AB-Consult NC Generator Error: no active design open."
      )
      (null(fmtInt) || fmtInt < 1 || fmtInt > 9
        sprintf(nil "AB-Consult NC Generator Error: formatInt must be an integer 1..9 (got %L)." formatInt)
      )
      (null(fmtDec) || fmtDec < 1 || fmtDec > 9
        sprintf(nil "AB-Consult NC Generator Error: formatDec must be an integer 1..9 (got %L)." formatDec)
      )
      (!car(dirCheck)
        sprintf(nil "AB-Consult NC Generator Error: %s" cadr(dirCheck))
      )
      (null(feedVal) || feedVal < 1
        sprintf(nil "AB-Consult NC Generator Error: feedrate must be an integer >= 1 (got %L)." feedrate)
      )
      (!runDrill && !runRoute
        "AB-Consult NC Generator Error: at least one of runDrill or runRoute must be enabled."
      )
      (t nil)
    )

    if( errMsg then
      axlMsgPut("%s" errMsg)
      when( interactive
        axlUIConfirm(errMsg 'error)
      )
      _abcRecordLastResult("nc_gen" nil ?errors list(errMsg))
    else
      brdDir = _abcGetBrdDir()
      outDir = _abcResolveToolOutputDir(outputDir "nc_gen" brdDir)
      designName = _abcGetDesignName()
      stem = _abcResolveToolPrefix(prefix "nc_gen" nil design ?emptyFallback nil)
      stemCheck = if( null(stem) then
        list(t nil)
      else
        _abcValidateStem(stem ?allowDot t ?allowPercent t)
      )

      if( !car(stemCheck) then
        errMsg = sprintf(nil "AB-Consult NC Generator Error: %s" cadr(stemCheck))
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm(errMsg 'error)
        )
        _abcRecordLastResult("nc_gen" nil ?outputDir outDir ?errors list(errMsg))
      else
        drillExt = _abcNcGetDrillExt()
        paramRes = _abcNcApplyParams(outDir brdDir fmtInt fmtDec feedVal)
        if( !paramRes then
          errMsg = sprintf(nil "Failed to write nc_param.txt in %s." outDir)
          when( interactive
            axlUIConfirm(errMsg 'error)
          )
          _abcRecordLastResult("nc_gen" nil ?outputDir outDir ?stem stem ?errors list(errMsg))
        else
          paramPaths = car(paramRes)
          foreach( w cadr(paramRes)
            warnings = cons(w warnings)
          )

          drillOk = t
          routeOk = t
          drillWarn = nil
          routeWarn = nil
          routeRan = nil
          finished = nil
          tmpNcToken = "__abc_nc_tmp__"
          renamedDrillFiles = nil
          stashedRoutes = nil
          hasSlots = nil
          slotlessSuccess = nil

          when( runRoute
            hasSlots = _abcNcBoardHasSlotsOrRoutePaths(design)
          )

          _abcNcCleanupTempDrillFiles(outDir tmpNcToken drillExt)

          unwindProtect(
            progn(
              _abcRunInOutputDir(brdDir outDir
                lambda( ()
                  when( runDrill
                    drillCmd = sprintf(nil "nctape -$ -q -o -n \"%s.brd\" %%s" tmpNcToken)
                    drillRes = axlRunBatchDBProgram(
                      "nctape"
                      drillCmd
                      ?logfile "ncdrill"
                      ?startMsg "AB-Consult NC Drill Generator"
                      ?reloadDB nil
                      ?noUnload nil
                      ?noLogview t
                      ?warnProgram t
                    )
                    drillOk = (drillRes == t || drillRes == 0 || drillRes == 1)
                    drillWarn = (drillRes == 1)
                    when( drillOk
                      renamedDrillFiles = _abcNcRenameTempDrillFiles(outDir tmpNcToken stem drillExt)
                    )
                  )
                  when( drillOk && runRoute
                    let( (routeTmp)
                      stashedRoutes = _abcNcStashExistingRouteFiles(outDir stem)
                      routeRan = t
                      routeTmp = if( null(stem) || stem == "" || nindex(stem "%") then tmpNcToken else stem )
                      rouTarget = _abcJoinPath(outDir strcat(routeTmp ".rou"))
                      altDesign = if( nindex(designName "%") then tmpNcToken else designName )
                      routeCmd = sprintf(nil "ncroute -$ -o \"%s\" -q -n \"%s.brd\" %%s"
                        _abcEscapePercent(rouTarget) _abcEscapePercent(altDesign))
                      routeRes = axlRunBatchDBProgram(
                        "ncroute"
                        routeCmd
                        ?logfile "ncroute"
                        ?startMsg "AB-Consult NC Route Generator"
                        ?reloadDB nil
                        ?noUnload nil
                        ?noLogview t
                        ?warnProgram t
                      )
                      routeOk = (routeRes == t || routeRes == 0 || routeRes == 1)
                      routeWarn = (routeRes == 1)
                      when( routeOk && routeTmp != stem
                        _abcNcRenameTempRouteFiles(outDir tmpNcToken stem)
                      )
                    )
                  )
                )
              )
              finished = t
            )
            progn(
              _abcNcCleanupTempDrillFiles(outDir tmpNcToken drillExt)
              when( !finished && stashedRoutes
                _abcNcFinalizeRouteStash(stashedRoutes t)
              )
            )
          )

          drillLogHint = _abcResolveLogPath(brdDir "ncdrill.log" outDir)
          routeLogHint = _abcResolveLogPath(brdDir "ncroute.log" outDir)

          ; Inspect freshly generated files BEFORE finalizing route stash
          let( (listed)
            listed = _abcNcListMatchingFiles(outDir stem drillExt (runDrill && drillOk) (runRoute && drillOk && routeRan))
            drillFiles = if( runDrill && drillOk then renamedDrillFiles else nil )
            routeFiles = if( runRoute && drillOk && routeRan then cadr(listed) else nil )
            toolFiles  = caddr(listed)
          )

          ; Validate non-empty files
          emptyFiles = nil
          generatedFullPaths = nil
          foreach( fn drillFiles
            fp = _abcJoinPath(outDir fn)
            if( isFile(fp) && fileLength(fp) > 0 then
              generatedFullPaths = cons(fp generatedFullPaths)
            else
              emptyFiles = cons(fn emptyFiles)
            )
          )
          foreach( fn routeFiles
            fp = _abcJoinPath(outDir fn)
            if( isFile(fp) && fileLength(fp) > 0 then
              generatedFullPaths = cons(fp generatedFullPaths)
            else
              emptyFiles = cons(fn emptyFiles)
            )
          )
          foreach( fn toolFiles
            fp = _abcJoinPath(outDir fn)
            when( isFile(fp) && fileLength(fp) > 0
              generatedFullPaths = cons(fp generatedFullPaths)
            )
          )
          generatedFullPaths = reverse(generatedFullPaths)
          emptyFiles = reverse(emptyFiles)

          ; Verify Drill requirements
          when( runDrill
            unless( drillOk
              errMsg = sprintf(nil "nctape failed (status=%L). See %s." drillRes drillLogHint)
              errors = cons(errMsg errors)
            )
            when( drillOk && null(drillFiles)
              errMsg = sprintf(nil "nctape succeeded but produced 0 .%s files. See %s." drillExt drillLogHint)
              errors = cons(errMsg errors)
              drillOk = nil
            )
            when( drillWarn
              warnMsg = sprintf(nil "nctape exited with warnings (status=1) — review %s" drillLogHint)
              warnings = cons(warnMsg warnings)
            )
          )

          ; Verify Route requirements (including slotless-board handling)
          when( runRoute && drillOk
            cond(
              (!routeOk
                errMsg = sprintf(nil "ncroute failed (status=%L). See %s." routeRes routeLogHint)
                errors = cons(errMsg errors)
              )
              (routeFiles
                when( routeWarn
                  warnMsg = sprintf(nil "ncroute exited with warnings (status=1) — review %s" routeLogHint)
                  warnings = cons(warnMsg warnings)
                )
              )
              (!hasSlots
                slotlessSuccess = t
                warnMsg = sprintf(nil "Board has no slot holes or NCROUTE_PATH segments; ncroute produced 0 .rou files (slotless board). See %s." routeLogHint)
                axlMsgPut("AB-Consult NC Generator Warning: %s" warnMsg)
                warnings = cons(warnMsg warnings)
              )
              (t
                errMsg = sprintf(nil "ncroute produced 0 .rou files even though board contains slot holes or NCROUTE_PATH. See %s." routeLogHint)
                errors = cons(errMsg errors)
                routeOk = nil
              )
            )
          )

          when( emptyFiles
            errMsg = sprintf(nil "Generated NC output file(s) are 0 bytes: %s" buildString(emptyFiles ", "))
            errors = cons(errMsg errors)
          )

          ; Finalize route stash: restore if ncroute did not run or failed, else promote/clean
          when( runRoute && stashedRoutes
            _abcNcFinalizeRouteStash(stashedRoutes (!drillOk || !routeRan || !routeOk))
          )

          warnings = reverse(warnings)
          errors = reverse(errors)
          ok = (drillOk && routeOk && null(errors) && null(emptyFiles))

          if( !ok then
            foreach( errMsg errors
              axlMsgPut("AB-Consult NC Generator Error: %s" errMsg)
            )
            when( interactive
              axlUIConfirm(
                sprintf(nil "NC generation failed.\n%s" buildString(errors "\n"))
                'error
              )
            )
            _abcRecordLastResult("nc_gen" nil
              ?outputDir outDir
              ?stem stem
              ?generatedFiles generatedFullPaths
              ?warnings warnings
              ?errors errors
              ?details list(nil
                'drillCount length(drillFiles)
                'routeCount length(routeFiles)
                'drillFiles drillFiles
                'routeFiles routeFiles
                'toolFiles toolFiles
                'slotless slotlessSuccess
                'hasSlots hasSlots
                'drillLogPath drillLogHint
                'routeLogPath routeLogHint
              )
            )
          else
            axlMsgPut("AB-Consult Drill / Route Generator complete")
            axlMsgPut("  Parameters written: %s" buildString(paramPaths ", "))
            axlMsgPut("  Settings: Metric | Enhanced Excellon | Format=%d.%d | Offset=0,0 | Absolute | No Zero/Equal Suppression"
              fmtInt fmtDec)
            axlMsgPut("  Options: Increasing | Auto Tool + Tool List | Separate P/NP | Repeat Codes | Optimize | Layer Pair | No Back/Counterdrill")
            axlMsgPut("  Output directory: %s (prefix=%s)" outDir if( stringp(stem) && stem != "" then stem else "(none)" ))
            when( runDrill
              axlMsgPut("  NC Drill (.%s, %d file(s)): %s%s"
                drillExt length(drillFiles)
                if( drillFiles then buildString(drillFiles ", ") else "none" )
                if( drillWarn then sprintf(nil " (warnings — see %s)" drillLogHint) else "" ))
            )
            when( runRoute
              axlMsgPut("  NC Route (.rou, %d file(s)): %s%s"
                length(routeFiles)
                if( routeFiles then buildString(routeFiles ", ") else "none" )
                cond(
                  (slotlessSuccess " (slotless board — no slots or NCROUTE_PATH)")
                  (routeWarn sprintf(nil " (warnings — see %s)" routeLogHint))
                  (t "")
                ))
            )
            when( toolFiles
              axlMsgPut("  Tool list file(s): %s" buildString(toolFiles ", "))
            )
            axlMsgPut("  Note: .brd file was not modified or auto-saved.")

            _abcRecordLastResult("nc_gen" t
              ?outputDir outDir
              ?stem stem
              ?generatedFiles generatedFullPaths
              ?warnings warnings
              ?details list(nil
                'drillCount length(drillFiles)
                'routeCount length(routeFiles)
                'drillFiles drillFiles
                'routeFiles routeFiles
                'toolFiles toolFiles
                'slotless slotlessSuccess
                'hasSlots hasSlots
                'drillLogPath drillLogHint
                'routeLogPath routeLogHint
              )
            )
          )
        )
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Inline Modal Form Callback & Launcher
;-----------------------------------------------------------------------------

procedure( _abcNcMainFormCB(fw)
  let( (pfx oDir startDir picked normStem stemCheck dirCheck fmtInt fmtDec runDrill runRoute errMsg)
    cond(
      (fw->curField == "browse_btn"
        oDir = _abcTrim(axlFormGetField(fw "output_dir"))
        startDir = _abcResolveOutputDir(oDir)
        unless( isDir(startDir)
          startDir = _abcGetBrdDir()
        )
        picked = axlDMDirectoryBrowse(startDir t ?title "Select Output Directory")
        when( stringp(picked) && picked != ""
          axlFormSetField(fw "output_dir" axlOSSlash(picked))
        )
      )
      (fw->curField == "save_btn" || fw->curField == "save_run_btn"
        pfx      = _abcTrim(axlFormGetField(fw "prefix"))
        oDir     = _abcTrim(axlFormGetField(fw "output_dir"))
        fmtInt   = _abcParseInt(axlFormGetField(fw "fmt_int"))
        fmtDec   = _abcParseInt(axlFormGetField(fw "fmt_dec"))
        runDrill = if( axlFormGetField(fw "run_drill") then t else nil )
        runRoute = if( axlFormGetField(fw "run_route") then t else nil )

        stemCheck = if( pfx == "" then
          list(t nil)
        else
          normStem = _abcNormalizeBaseStem(pfx)
          _abcValidateStem(normStem ?allowDot t ?allowPercent t)
        )
        dirCheck = _abcValidateOutputDir(oDir)

        errMsg = cond(
          (!car(stemCheck)
            cadr(stemCheck)
          )
          (!car(dirCheck)
            cadr(dirCheck)
          )
          (null(fmtInt) || fmtInt < 1 || fmtInt > 9
            "Excellon integer places must be an integer between 1 and 9."
          )
          (null(fmtDec) || fmtDec < 1 || fmtDec > 9
            "Excellon decimal places must be an integer between 1 and 9."
          )
          (!runDrill && !runRoute
            "Select at least one output: Generate NC Drill or Generate NC Route."
          )
          (t nil)
        )

        if( errMsg then
          axlUIConfirm(errMsg 'error)
        else
          fw->abcPrefix   = pfx
          fw->abcOutputDir = oDir
          fw->abcFmtInt   = fmtInt
          fw->abcFmtDec   = fmtDec
          fw->abcRunDrill = runDrill
          fw->abcRunRoute = runRoute
          fw->abcAction   = if( fw->curField == "save_btn" then 'save else 'save_run )
          axlFormClose(fw)
        )
      )
      (fw->curField == "cancel_btn" || fw->doneState != 0
        fw->abcAction = 'cancel
        axlFormClose(fw)
      )
    )
  )
)

procedure( _abcNcShowMainForm()
  let( (design brdDir defaultStem defaultOutDir savedFmtInt savedFmtDec savedDrill savedRoute
        formSym fw action pfx oDir relOut fmtInt fmtDec runDrill runRoute runOk)
    design = axlDBGetDesign()
    if( !design then
      axlMsgPut("AB-Consult NC Generator Error: no active design open.")
      axlUIConfirm("No active design open." 'error)
      _abcResetLastResult("nc_gen")
      _abcRecordLastResult("nc_gen" nil ?errors list("No active design open."))
      nil
    else
      brdDir = _abcGetBrdDir()
      defaultStem = _abcGetUiInitialPrefix("nc_gen" nil design)
      defaultOutDir = _abcResolveToolOutputDir(nil "nc_gen" brdDir)
      savedFmtInt = _abcGetIntSetting("nc_gen" "format_int" 3)
      when( savedFmtInt < 1 || savedFmtInt > 9 savedFmtInt = 3 )
      savedFmtDec = _abcGetIntSetting("nc_gen" "format_dec" 5)
      when( savedFmtDec < 1 || savedFmtDec > 9 savedFmtDec = 5 )
      savedDrill = _abcGetBoolSetting("nc_gen" "run_drill" t)
      savedRoute = _abcGetBoolSetting("nc_gen" "run_route" t)

      formSym = gensym('_abcNcMainForm)
      set(formSym nil)
      fw = axlFormCreate(
        formSym
        list("abc_nc_gen_main" _abcNcMainFormDefn)
        '("center" "block" "msglines" 0)
        '_abcNcMainFormCB
        t
        nil
      )
      if( !fw then
        nil
      else
        fw->abcAction = nil
        axlFormSetField(fw "prefix" defaultStem)
        axlFormSetField(fw "output_dir" defaultOutDir)
        axlFormSetField(fw "fmt_int" savedFmtInt)
        axlFormSetField(fw "fmt_dec" savedFmtDec)
        axlFormSetField(fw "run_drill" savedDrill)
        axlFormSetField(fw "run_route" savedRoute)

        axlFormDisplay(fw)
        axlUIWBlock(fw)

        action   = fw->abcAction
        pfx      = fw->abcPrefix
        oDir     = fw->abcOutputDir
        fmtInt   = fw->abcFmtInt
        fmtDec   = fw->abcFmtDec
        runDrill = fw->abcRunDrill
        runRoute = fw->abcRunRoute
        set(formSym nil)

        cond(
          (action == 'save || action == 'save_run
            relOut = _abcToRelativeOutputDir(oDir brdDir)
            _abcSetSectionSettings("nc_gen" list(
              list("prefix" pfx)
              list("output_dir" relOut)
              list("format_int" fmtInt)
              list("format_dec" fmtDec)
              list("run_drill" runDrill)
              list("run_route" runRoute)
            ))
            if( action == 'save then
              axlMsgPut("AB-Consult Drill / Route Generator: settings saved to ABC_SETTINGS (remember to save .brd).")
              t
            else
              runOk = abcNcGenRun(
                ?formatInt fmtInt
                ?formatDec fmtDec
                ?prefix pfx
                ?outputDir oDir
                ?runDrill runDrill
                ?runRoute runRoute
                ?feedrate 1
                ?interactive t
              )
              runOk
            )
          )
          (t nil)
        )
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Interactive / CLI Command Entry Point
;-----------------------------------------------------------------------------

procedure( abcNcGenCmd(@rest args)
  let( (parsed)
    parsed = _abcParseCliArgs(args)
    cond(
      (!parsed->ok
        _abcResetLastResult("nc_gen")
        _abcRecordLastResult("nc_gen" nil ?errors list(parsed->errMsg))
        axlMsgPut("AB-Consult NC Generator Error: %s" parsed->errMsg)
        nil
      )
      (parsed->interactive
        _abcNcShowMainForm()
      )
      (t
        abcNcGenRun(
          ?outputDir parsed->outputDir
          ?prefix parsed->prefix
          ?interactive nil
        )
      )
    )
  )
)

axlCmdRegister("abc_nc_gen" 'abcNcGenCmd ?cmdType "interactive")
