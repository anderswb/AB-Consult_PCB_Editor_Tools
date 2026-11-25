;=============================================================================
; AB-Consult - IPC-D-356(A) Netlist Generator for Cadence PCB Editor 23.1
; Exports bare-board electrical test netlists via Cadence ipc356_out,
; defaulting to IPC-D-356A (-A) for formal P NNAME long-net aliasing,
; with truncation/collision auditing and Option A naming.
;=============================================================================

;-----------------------------------------------------------------------------
; Inline Form Definition (finline.il rules)
; Rules (Cadence SPB 23.1 finline.il):
;   - Every non-blank line must contain a tab character
;   - Escape double quotes with \"
;   - Escape or avoid parentheses ()
;-----------------------------------------------------------------------------

_abcIpcMainFormDefn = '("
	FILE_TYPE=FORM_DEFN VERSION=2
	FORM
	FIXED
	PORT 64 27
	HEADER \"AB-Consult - IPC-D-356A Netlist\"

	TILE

	TEXT \"Prefix:\"
	FLOC 2 2
	ENDTEXT

	FIELD prefix
	FLOC 18 2
	STRFILLIN 42 128
	ENDFIELD

	TEXT \"Output Directory:\"
	FLOC 2 5
	ENDTEXT

	FIELD output_dir
	FLOC 18 5
	STRFILLIN 31 512
	ENDFIELD

	FIELD browse_btn
	FLOC 52 5
	MENUBUTTON \"Browse...\" 10 3
	ENDFIELD

	GROUP \"IPC Format\"
	GLOC 2 8
	GSIZE 60 6
	ENDGROUP

	FIELD fmt_356a
	FLOC 4 10
	CHECKLIST \"IPC-D-356A - Recommended, preserves long net names\" \"fmt_grp\"
	ENDFIELD

	FIELD fmt_356
	FLOC 4 12
	CHECKLIST \"IPC-D-356 - Legacy\" \"fmt_grp\"
	ENDFIELD

	GROUP \"Export Options\"
	GLOC 2 15
	GSIZE 60 7
	ENDGROUP

	FIELD ignore_backdrill
	FLOC 4 17
	CHECKLIST \"Ignore backdrill data\"
	ENDFIELD

	FIELD ignore_wirebond
	FLOC 33 17
	CHECKLIST \"Ignore wirebond / die layers\"
	ENDFIELD

	FIELD export_embedded
	FLOC 4 19
	CHECKLIST \"Export embedded components\"
	ENDFIELD

	FIELD cancel_btn
	FLOC 10 23
	MENUBUTTON \"Cancel\" 12 3
	ENDFIELD

	FIELD save_btn
	FLOC 25 23
	MENUBUTTON \"Save\" 12 3
	ENDFIELD

	FIELD save_run_btn
	FLOC 40 23
	MENUBUTTON \"Save && Run\" 14 3
	ENDFIELD

	ENDTILE
	ENDFORM
")

;-----------------------------------------------------------------------------
; Format & Argument Helpers
;-----------------------------------------------------------------------------

procedure( _abcIpcNormalizeFormat(fmtRaw)
  let( (s)
    s = upperCase(_abcTrim(fmtRaw))
    cond(
      (s == "" || s == "356A" || s == "IPC-D-356A" || s == "A"
        "356A"
      )
      (s == "356" || s == "IPC-D-356"
        "356"
      )
      (t nil)
    )
  )
)

procedure( _abcIpcSanitizeArg(val maxLen)
  let( (s)
    s = _abcTrim(val)
    when( s != ""
      s = _abcReplaceToken(s "\"" "'")
      when( fixp(maxLen) && maxLen > 0 && strlen(s) > maxLen
        s = substring(s 1 maxLen)
      )
    )
    s
  )
)

procedure( _abcIpcFormatPreview(items maxItems)
  let( (total shown count item)
    total = length(items)
    if( total <= maxItems then
      buildString(items ", ")
    else
      shown = nil
      count = 0
      foreach( item items
        when( count < maxItems
          shown = cons(item shown)
          count++
        )
      )
      sprintf(nil "%s, ... (+%d more)" buildString(reverse(shown) ", ") (total - maxItems))
    )
  )
)

;-----------------------------------------------------------------------------
; Board Truncation & Collision Audit
;-----------------------------------------------------------------------------

procedure( _abcIpcAuditDesign(design)
  let( (aliasedNets truncatedNets net nName nLen
        refdesByPfx6 seenRefdes truncatedRefdes refdesCollisions
        truncatedPins pinCollisions
        comp sym refdes rLen pfx6 existing
        pinsByPfx4 seenPins pin pnum pLen pfx4
        k items sortedItems)
    aliasedNets = nil
    truncatedNets = nil
    when( design && design->nets
      foreach( net design->nets
        when( net && stringp(net->name)
          nName = _abcTrim(net->name)
          when( nName != "" && upperCase(nName) != "N/C"
            nLen = strlen(nName)
            cond(
              (nLen > 63
                truncatedNets = cons(nName truncatedNets)
              )
              (nLen > 14
                aliasedNets = cons(nName aliasedNets)
              )
            )
          )
        )
      )
    )

    refdesByPfx6 = makeTable("abcIpcRefdes6" nil)
    seenRefdes = makeTable("abcIpcSeenRefdes" nil)
    truncatedRefdes = nil
    truncatedPins = nil
    pinCollisions = nil

    when( design && design->components
      foreach( comp design->components
        sym = (and comp comp->symbol)
        when( sym
          refdes = cond(
            (stringp(comp->name) && _abcTrim(comp->name) != "" _abcTrim(comp->name))
            (stringp(sym->refdes) && _abcTrim(sym->refdes) != "" _abcTrim(sym->refdes))
            (t "")
          )
          when( refdes != ""
            unless( seenRefdes[refdes]
              seenRefdes[refdes] = t
              rLen = strlen(refdes)
              when( rLen > 6
                truncatedRefdes = cons(refdes truncatedRefdes)
              )
              pfx6 = if( rLen > 6 then substring(refdes 1 6) else refdes )
              existing = refdesByPfx6[pfx6]
              unless( member(refdes existing)
                refdesByPfx6[pfx6] = cons(refdes existing)
              )
            )

            pinsByPfx4 = makeTable("abcIpcPins4" nil)
            seenPins = makeTable("abcIpcSeenPins" nil)
            when( sym->pins
              foreach( pin sym->pins
                when( pin && stringp(pin->number)
                  pnum = _abcTrim(pin->number)
                  when( pnum != "" && !seenPins[pnum]
                    seenPins[pnum] = t
                    pLen = strlen(pnum)
                    when( pLen > 4
                      truncatedPins = cons(sprintf(nil "%s.%s" refdes pnum) truncatedPins)
                    )
                    pfx4 = if( pLen > 4 then substring(pnum 1 4) else pnum )
                    existing = pinsByPfx4[pfx4]
                    unless( member(pnum existing)
                      pinsByPfx4[pfx4] = cons(pnum existing)
                    )
                  )
                )
              )
            )

            foreach( k pinsByPfx4
              items = pinsByPfx4[k]
              when( items && length(items) > 1
                sortedItems = _abcSortNat(items)
                pinCollisions = cons(sprintf(nil "%s: %s -> %s" refdes buildString(sortedItems ", ") k) pinCollisions)
              )
            )
          )
        )
      )
    )

    refdesCollisions = nil
    foreach( k refdesByPfx6
      items = refdesByPfx6[k]
      when( items && length(items) > 1
        sortedItems = _abcSortNat(items)
        refdesCollisions = cons(sprintf(nil "%s -> %s" buildString(sortedItems ", ") k) refdesCollisions)
      )
    )

    list(nil
      'aliasedNets _abcSortNat(reverse(aliasedNets))
      'truncatedNets _abcSortNat(reverse(truncatedNets))
      'truncatedRefdes _abcSortNat(reverse(truncatedRefdes))
      'refdesCollisions _abcSortNat(reverse(refdesCollisions))
      'truncatedPins _abcSortNat(reverse(truncatedPins))
      'pinCollisions _abcSortNat(reverse(pinCollisions))
    )
  )
)

;-----------------------------------------------------------------------------
; Output File Structural Verification & Log Parser
;-----------------------------------------------------------------------------

procedure( _abcIpcVerifyOutputFile(ipcPath fmt)
  let( (inPort line trimmed hasHeaderP hasVer356A hasTerminator999
        pNnameCount dataRecordCount prefix3 ok errMsg)
    hasHeaderP = nil
    hasVer356A = nil
    hasTerminator999 = nil
    pNnameCount = 0
    dataRecordCount = 0
    ok = nil
    errMsg = nil

    cond(
      (!isFile(ipcPath)
        errMsg = sprintf(nil "Generated IPC file not found: %s" ipcPath)
      )
      (fileLength(ipcPath) <= 0
        errMsg = sprintf(nil "Generated IPC file is 0 bytes: %s" ipcPath)
      )
      (t
        inPort = infile(ipcPath)
        if( !inPort then
          errMsg = sprintf(nil "Could not open generated IPC file for verification: %s" ipcPath)
        else
          unwindProtect(
            while( gets(line inPort)
              trimmed = _abcTrim(line)
              when( strlen(line) >= 3
                prefix3 = substring(line 1 3)
                cond(
                  (prefix3 == "P  "
                    hasHeaderP = t
                    when( strlen(line) >= 17 && substring(line 1 17) == "P  VER IPC-D-356A"
                      hasVer356A = t
                    )
                    when( strlen(line) >= 8 && substring(line 1 8) == "P  NNAME"
                      pNnameCount++
                    )
                  )
                  (member(prefix3 '("317" "327" "367" "017" "027"))
                    dataRecordCount++
                  )
                  (trimmed == "999" || prefix3 == "999"
                    hasTerminator999 = t
                  )
                )
              )
            )
            close(inPort)
          )
          cond(
            (!hasHeaderP
              errMsg = "Generated IPC file is missing P header records."
            )
            (fmt == "356A" && !hasVer356A
              errMsg = "Generated IPC-D-356A file is missing 'P  VER IPC-D-356A' header."
            )
            (!hasTerminator999
              errMsg = "Generated IPC file is missing '999' end-of-job terminator."
            )
            (t
              ok = t
            )
          )
        )
      )
    )

    list(nil
      'ok ok
      'errMsg errMsg
      'pNnameCount pNnameCount
      'dataRecordCount dataRecordCount
    )
  )
)

procedure( _abcIpcParseLog(logPath)
  let( (inPort line trimmed padstackTruncs mechSkipped otherWarns otherErrs tok)
    padstackTruncs = nil
    mechSkipped = 0
    otherWarns = nil
    otherErrs = nil

    when( stringp(logPath) && isFile(logPath)
      inPort = infile(logPath)
      when( inPort
        unwindProtect(
          while( gets(line inPort)
            trimmed = _abcTrim(line)
            cond(
              (pcreMatchp("^Warning:\\s+String\\s+\\S+\\s+exceeds record length\\s+on line\\s+[0-9]+\\s+at column\\s+4$" trimmed)
                tok = parseString(trimmed " \t")
                when( length(tok) >= 3
                  padstackTruncs = cons(caddr(tok) padstackTruncs)
                )
              )
              (pcreMatchp("^Warning:\\s+Found a mechanical pin at location" trimmed)
                mechSkipped++
              )
              (pcreMatchp("^Warning:" trimmed)
                otherWarns = cons(trimmed otherWarns)
              )
              (pcreMatchp("^Error:" trimmed)
                otherErrs = cons(trimmed otherErrs)
              )
            )
          )
          close(inPort)
        )
      )
    )

    list(nil
      'padstackCommentTruncations _abcSortNat(reverse(padstackTruncs))
      'mechPinSkippedCount mechSkipped
      'otherWarnings reverse(otherWarns)
      'otherErrors reverse(otherErrs)
    )
  )
)

;-----------------------------------------------------------------------------
; Core IPC-D-356(A) Runner (Decoupled Headless + Interactive API)
;-----------------------------------------------------------------------------

procedure( abcIpc356Run(@key (prefix nil) (outputDir nil) (format "356A")
                             (title nil) (boardId nil) (revision nil)
                             (ignoreBackdrill nil) (ignoreWirebond nil)
                             (exportEmbedded nil) (interactive nil))
  let( (design dirCheck fmt brdDir outDir stem stemCheck
        audit cmdParts titleVal idVal revVal cmdFmt
        tmpName tmpPath targetPath batchRes statusOk
        verifyRes logPath logInfo placedOk
        warnings errors errMsg warnMsg popupMsg ok details
        aliasedNets truncNets truncRefdes refdesCols truncPins pinCols
        padTruncs mechSkipped otherLogWarns)

    _abcResetLastResult("ipc356")
    warnings = nil
    errors = nil
    design = axlDBGetDesign()
    dirCheck = _abcValidateOutputDir(outputDir)
    fmt = _abcIpcNormalizeFormat(format)

    cond(
      (!design
        errMsg = "AB-Consult IPC-D-356A Error: no active design open."
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm("No active design open." 'error)
        )
        _abcRecordLastResult("ipc356" nil ?errors list(errMsg))
      )
      (!car(dirCheck)
        errMsg = sprintf(nil "AB-Consult IPC-D-356A Error: %s" cadr(dirCheck))
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm(cadr(dirCheck) 'error)
        )
        _abcRecordLastResult("ipc356" nil ?errors list(errMsg))
      )
      (!fmt
        errMsg = sprintf(nil "AB-Consult IPC-D-356A Error: invalid format %L (expected \"356A\" or \"356\")." format)
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm(errMsg 'error)
        )
        _abcRecordLastResult("ipc356" nil ?errors list(errMsg))
      )
      (t
        axlDBRefreshId(nil)
        design = axlDBGetDesign()

        brdDir = _abcGetBrdDir()
        outDir = _abcResolveToolOutputDir(outputDir "ipc356" brdDir)
        stem = _abcResolveToolPrefix(prefix "ipc356" nil design ?emptyFallback _abcGetDesignName())
        stemCheck = _abcValidateStem(stem ?allowDot t ?allowPercent t)

        if( !car(stemCheck) then
          errMsg = sprintf(nil "AB-Consult IPC-D-356A Error: %s" cadr(stemCheck))
          axlMsgPut("%s" errMsg)
          when( interactive
            axlUIConfirm(cadr(stemCheck) 'error)
          )
          _abcRecordLastResult("ipc356" nil ?outputDir outDir ?errors list(errMsg))
        else
          if( !_abcEnsureDir(outDir) then
            errMsg = sprintf(nil "AB-Consult IPC-D-356A Error: could not create output directory %s." outDir)
            axlMsgPut("%s" errMsg)
            when( interactive
              axlUIConfirm(errMsg 'error)
            )
            _abcRecordLastResult("ipc356" nil ?outputDir outDir ?stem stem ?errors list(errMsg))
          else
            audit = _abcIpcAuditDesign(design)

            titleVal = _abcIpcSanitizeArg(if( _abcTrim(title) != "" then title else stem ) 72)
            idVal = _abcIpcSanitizeArg(boardId 5)
            revVal = _abcIpcSanitizeArg(revision 1)

            cmdParts = list("ipc356_out" "-$")
            when( fmt == "356A"
              cmdParts = append1(cmdParts "-A")
            )
            when( titleVal != ""
              cmdParts = append1(cmdParts sprintf(nil "-t \"%s\"" _abcEscapePercent(titleVal)))
            )
            when( idVal != ""
              cmdParts = append1(cmdParts sprintf(nil "-i \"%s\"" _abcEscapePercent(idVal)))
            )
            when( revVal != ""
              cmdParts = append1(cmdParts sprintf(nil "-r \"%s\"" _abcEscapePercent(revVal)))
            )
            when( ignoreBackdrill
              cmdParts = append1(cmdParts "-b")
            )
            when( ignoreWirebond
              cmdParts = append1(cmdParts "-c")
            )
            when( exportEmbedded
              cmdParts = append1(cmdParts "-e")
            )
            tmpName = "__abc_ipc_tmp__.ipc"
            tmpPath = _abcJoinPath(outDir tmpName)
            targetPath = _abcJoinPath(outDir strcat(stem ".ipc"))
            cmdParts = append1(cmdParts "%s")
            cmdParts = append1(cmdParts tmpName)
            cmdFmt = buildString(cmdParts " ")

            _abcRemoveFileSafe(tmpPath)
            batchRes = nil
            verifyRes = nil
            placedOk = nil

            unwindProtect(
              progn(
                batchRes = _abcRunInOutputDir(brdDir outDir
                  lambda( ()
                    axlRunBatchDBProgram(
                      "ipc356_out"
                      cmdFmt
                      ?logfile "ipc356_out"
                      ?startMsg "AB-Consult IPC-D-356A Netlist"
                      ?reloadDB nil
                      ?noUnload nil
                      ?noLogview t
                      ?warnProgram t
                    )
                  )
                )
                statusOk = (batchRes == t || batchRes == 0 || batchRes == 1)
                when( statusOk
                  verifyRes = _abcIpcVerifyOutputFile(tmpPath fmt)
                  when( verifyRes->ok
                    placedOk = _abcBackupAndPlaceFile(tmpPath targetPath)
                    unless( placedOk
                      errors = cons(sprintf(nil "Failed to place generated IPC file at %s" targetPath) errors)
                    )
                  )
                )
              )
              _abcRemoveFileSafe(tmpPath)
            )

            logPath = _abcResolveLogPath(brdDir "ipc356_out.log" outDir)
            logInfo = _abcIpcParseLog(logPath)

            unless( statusOk
              errors = cons(sprintf(nil "'ipc356_out' failed (exit status=%L). See %s." batchRes logPath) errors)
            )
            when( statusOk && verifyRes && !verifyRes->ok
              errors = cons(verifyRes->errMsg errors)
            )
            errors = reverse(errors)

            aliasedNets   = audit->aliasedNets
            truncNets     = audit->truncatedNets
            truncRefdes   = audit->truncatedRefdes
            refdesCols    = audit->refdesCollisions
            truncPins     = audit->truncatedPins
            pinCols       = audit->pinCollisions
            padTruncs     = logInfo->padstackCommentTruncations
            mechSkipped   = logInfo->mechPinSkippedCount
            otherLogWarns = logInfo->otherWarnings

            when( refdesCols
              warnings = cons(sprintf(nil "RefDes 6-char truncation COLLISION(S) (%d): %s"
                length(refdesCols) _abcIpcFormatPreview(refdesCols 6)) warnings)
            )
            when( truncRefdes
              warnings = cons(sprintf(nil "RefDes exceeding 6 chars (%d, truncated by IPC-D-356): %s"
                length(truncRefdes) _abcIpcFormatPreview(truncRefdes 8)) warnings)
            )
            when( pinCols
              warnings = cons(sprintf(nil "Pin 4-char truncation COLLISION(S) (%d): %s"
                length(pinCols) _abcIpcFormatPreview(pinCols 6)) warnings)
            )
            when( truncPins
              warnings = cons(sprintf(nil "Pin numbers exceeding 4 chars (%d, truncated by IPC-D-356): %s"
                length(truncPins) _abcIpcFormatPreview(truncPins 8)) warnings)
            )
            when( truncNets
              warnings = cons(sprintf(nil "Net names exceeding 63 chars (%d, truncated in P NNAME): %s"
                length(truncNets) _abcIpcFormatPreview(truncNets 6)) warnings)
            )
            when( fmt == "356" && aliasedNets
              warnings = cons(sprintf(nil "Legacy IPC-D-356 selected with %d net(s) > 14 chars (written as C comments only; use IPC-D-356A for formal P NNAME aliases)."
                length(aliasedNets)) warnings)
            )
            foreach( warnMsg otherLogWarns
              warnings = cons(sprintf(nil "ipc356_out: %s" warnMsg) warnings)
            )
            warnings = reverse(warnings)

            ok = (statusOk && verifyRes && verifyRes->ok && placedOk && null(errors))

            details = list(nil
              'format fmt
              'batchStatus batchRes
              'logPath logPath
              'pNnameCount (if verifyRes then verifyRes->pNnameCount else 0)
              'dataRecordCount (if verifyRes then verifyRes->dataRecordCount else 0)
              'aliasedNetCount length(aliasedNets)
              'truncatedNets truncNets
              'truncatedRefdes truncRefdes
              'refdesCollisions refdesCols
              'truncatedPins truncPins
              'pinCollisions pinCols
              'padstackCommentTruncations padTruncs
              'mechPinSkippedCount mechSkipped
            )

            if( !ok then
              axlMsgPut("AB-Consult IPC-D-356A Error: netlist export failed (status=%L). See %s." batchRes logPath)
              foreach( errMsg errors
                axlMsgPut("  - %s" errMsg)
              )
              when( interactive
                axlUIConfirm(sprintf(nil "IPC-D-356A export failed (status=%L).\nCheck %s for details." batchRes logPath) 'error)
              )
              _abcRecordLastResult("ipc356" nil
                ?outputDir outDir
                ?stem stem
                ?warnings warnings
                ?errors errors
                ?details details
              )
            else
              if( warnings then
                axlMsgPut("AB-Consult IPC-D-356A Netlist complete (with %d warning(s))" length(warnings))
              else
                axlMsgPut("AB-Consult IPC-D-356A Netlist complete")
              )
              axlMsgPut("  Output file: %s" targetPath)
              axlMsgPut("  Format: IPC-D-%s (%d test records)" fmt verifyRes->dataRecordCount)
              when( aliasedNets
                if( fmt == "356A" then
                  axlMsgPut("  Long nets (15-63 chars): %d (preserved via P NNAME aliases)" length(aliasedNets))
                else
                  axlMsgPut("  Long nets (15-63 chars): %d (legacy C comments only)" length(aliasedNets))
                )
              )
              when( padTruncs
                axlMsgPut("  Info: %d long padstack name(s) truncated in C PADSTACK INFORMATION header comment only (no effect on electrical test records)." length(padTruncs))
              )
              when( mechSkipped > 0
                axlMsgPut("  Info: %d mechanical pin(s) without drill skipped by ipc356_out." mechSkipped)
              )
              foreach( warnMsg warnings
                axlMsgPut("  Warning: %s" warnMsg)
              )
              axlMsgPut("  Note: .brd file was not modified or auto-saved.")

              when( interactive && warnings
                popupMsg = strcat(
                  sprintf(nil "IPC-D-%s netlist exported to:\n%s\n\nWarnings detected:\n" fmt targetPath)
                  buildString(mapcar(lambda((w) strcat("- " w)) warnings) "\n")
                )
                axlUIConfirm(popupMsg 'warn)
              )

              _abcRecordLastResult("ipc356" t
                ?outputDir outDir
                ?stem stem
                ?generatedFiles list(targetPath)
                ?warnings warnings
                ?details details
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

procedure( _abcIpcMainFormCB(fw)
  let( (pfx oDir normStem stemCheck dirCheck startDir picked errMsg)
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
        pfx  = _abcTrim(axlFormGetField(fw "prefix"))
        oDir = _abcTrim(axlFormGetField(fw "output_dir"))
        stemCheck = if( pfx == "" then
          list(t nil)
        else
          normStem = _abcNormalizeBaseStem(pfx)
          _abcValidateStem(normStem ?allowDot t ?allowPercent t)
        )
        dirCheck = _abcValidateOutputDir(oDir)

        errMsg = cond(
          (!car(stemCheck) cadr(stemCheck))
          (!car(dirCheck) cadr(dirCheck))
          (t nil)
        )
        if( errMsg then
          axlUIConfirm(errMsg 'error)
        else
          fw->abcPrefix          = pfx
          fw->abcOutputDir       = oDir
          fw->abcFormat          = if( axlFormGetField(fw "fmt_356") then "356" else "356A" )
          fw->abcIgnoreBackdrill = if( axlFormGetField(fw "ignore_backdrill") then t else nil )
          fw->abcIgnoreWirebond  = if( axlFormGetField(fw "ignore_wirebond") then t else nil )
          fw->abcExportEmbedded  = if( axlFormGetField(fw "export_embedded") then t else nil )
          fw->abcAction          = if( fw->curField == "save_btn" then 'save else 'save_run )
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

procedure( _abcIpcShowMainForm()
  let( (design brdDir defaultStem defaultOutDir savedFmt savedBack savedWire savedEmb
        formSym fw action pfx oDir relOut fmt ignBack ignWire expEmb runOk)
    design = axlDBGetDesign()
    if( !design then
      axlMsgPut("AB-Consult IPC-D-356A Error: no active design open.")
      axlUIConfirm("No active design open." 'error)
      _abcResetLastResult("ipc356")
      _abcRecordLastResult("ipc356" nil ?errors list("No active design open."))
      nil
    else
      brdDir = _abcGetBrdDir()
      defaultStem = _abcGetUiInitialPrefix("ipc356" nil design)
      defaultOutDir = _abcResolveToolOutputDir(nil "ipc356" brdDir)
      savedFmt = _abcIpcNormalizeFormat(_abcGetSetting("ipc356" "format" "356A"))
      unless( savedFmt savedFmt = "356A" )
      savedBack = _abcGetBoolSetting("ipc356" "ignore_backdrill" nil)
      savedWire = _abcGetBoolSetting("ipc356" "ignore_wirebond" nil)
      savedEmb  = _abcGetBoolSetting("ipc356" "export_embedded" nil)

      formSym = gensym('_abcIpcMainForm)
      set(formSym nil)
      fw = axlFormCreate(
        formSym
        list("abc_ipc356_main" _abcIpcMainFormDefn)
        '("center" "block" "msglines" 0)
        '_abcIpcMainFormCB
        t
        nil
      )
      if( !fw then
        nil
      else
        fw->abcAction = nil
        axlFormSetField(fw "prefix" defaultStem)
        axlFormSetField(fw "output_dir" defaultOutDir)
        axlFormSetField(fw (if savedFmt == "356" then "fmt_356" else "fmt_356a") t)
        axlFormSetField(fw "ignore_backdrill" savedBack)
        axlFormSetField(fw "ignore_wirebond" savedWire)
        axlFormSetField(fw "export_embedded" savedEmb)

        axlFormDisplay(fw)
        axlUIWBlock(fw)

        action  = fw->abcAction
        pfx     = fw->abcPrefix
        oDir    = fw->abcOutputDir
        fmt     = fw->abcFormat
        ignBack = fw->abcIgnoreBackdrill
        ignWire = fw->abcIgnoreWirebond
        expEmb  = fw->abcExportEmbedded
        set(formSym nil)

        cond(
          (action == 'save || action == 'save_run
            relOut = _abcToRelativeOutputDir(oDir brdDir)
            _abcSetSectionSettings("ipc356" list(
              list("prefix" pfx)
              list("output_dir" relOut)
              list("format" fmt)
              list("ignore_backdrill" ignBack)
              list("ignore_wirebond" ignWire)
              list("export_embedded" expEmb)
            ))
            if( action == 'save then
              axlMsgPut("AB-Consult IPC-D-356A: settings saved to ABC_SETTINGS (remember to save .brd).")
              t
            else
              runOk = abcIpc356Run(
                ?outputDir oDir
                ?prefix pfx
                ?format fmt
                ?ignoreBackdrill ignBack
                ?ignoreWirebond ignWire
                ?exportEmbedded expEmb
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

procedure( abcIpc356Cmd(@rest args)
  let( (parsed)
    parsed = _abcParseCliArgs(args)
    cond(
      (!parsed->ok
        _abcResetLastResult("ipc356")
        _abcRecordLastResult("ipc356" nil ?errors list(parsed->errMsg))
        axlMsgPut("AB-Consult IPC-D-356A Error: %s" parsed->errMsg)
        nil
      )
      (parsed->interactive
        _abcIpcShowMainForm()
      )
      (t
        abcIpc356Run(
          ?outputDir parsed->outputDir
          ?prefix parsed->prefix
          ?interactive nil
        )
      )
    )
  )
)

axlCmdRegister("abc_ipc356_gen" 'abcIpc356Cmd ?cmdType "general")
