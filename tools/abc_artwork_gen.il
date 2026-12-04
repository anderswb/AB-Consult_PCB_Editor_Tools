;=============================================================================
; AB-Consult - Artwork Generator Tool for Cadence PCB Editor 23.1
; Invokes Cadence artwork to generate Gerber RS274X files for configured films,
; with optional Z-CTRL_* subfolder routing, empty-prefix support, and
; in-.brd ABC_SETTINGS persistence. Never auto-saves .brd.
;=============================================================================

;-----------------------------------------------------------------------------
; Inline Form Definition (finline.il rules)
; Rules (Cadence SPB 23.1 finline.il):
;   - Every non-blank line must contain a tab character
;   - Escape double quotes with \"
;   - Escape or avoid parentheses ()
;-----------------------------------------------------------------------------

_abcArtGenMainFormDefn = '("
	FILE_TYPE=FORM_DEFN VERSION=2
	FORM
	FIXED
	PORT 62 15
	HEADER \"AB-Consult - Artwork Generator\"

	TILE

	TEXT \"Prefix:\"
	FLOC 2 2
	ENDTEXT

	FIELD prefix
	FLOC 18 2
	STRFILLIN 40 128
	ENDFIELD

	TEXT \"Output Directory:\"
	FLOC 2 5
	ENDTEXT

	FIELD output_dir
	FLOC 18 5
	STRFILLIN 29 512
	ENDFIELD

	FIELD browse_btn
	FLOC 50 5
	MENUBUTTON \"Browse...\" 10 3
	ENDFIELD

	FIELD cancel_btn
	FLOC 10 10
	MENUBUTTON \"Cancel\" 12 3
	ENDFIELD

	FIELD save_btn
	FLOC 25 10
	MENUBUTTON \"Save\" 12 3
	ENDFIELD

	FIELD save_run_btn
	FLOC 40 10
	MENUBUTTON \"Save && Run\" 14 3
	ENDFIELD

	ENDTILE
	ENDFORM
")

;-----------------------------------------------------------------------------
; Artwork Discovery & Target Routing Helpers
;-----------------------------------------------------------------------------

procedure( _abcArtGenGetArtworkFilms()
  let( (artGrp f fObj doms out)
    artGrp = axlGetParam("artwork")
    out = nil
    when( artGrp && artGrp->groupMembers
      foreach( f artGrp->groupMembers
        when( stringp(f) && f != ""
          fObj = axlGetParam(strcat("artwork:" f))
          when( fObj
            doms = fObj->domains
            when( null(doms) || member("artwork" doms) || member('artwork doms)
              out = cons(f out)
            )
          )
        )
      )
    )
    reverse(out)
  )
)

procedure( _abcArtGenGetEffectiveSuffix(design)
  let( (propVal envVal)
    propVal = (and design design->prop design->prop->ARTWORK_SUFFIX)
    envVal = _abcGetEnvString("artwork_filename_suffix")
    cond(
      (stringp(propVal) && _abcTrim(propVal) != "" _abcTrim(propVal))
      (envVal envVal)
      (t "")
    )
  )
)

procedure( _abcArtGenIsZCtrlFilm(filmName)
  let( (low)
    low = lowerCase(_abcTrim(filmName))
    strlen(low) >= 7 && substring(low 1 7) == "z-ctrl_"
  )
)

procedure( _abcArtGenFilmFileName(stem filmName suffix)
  if( stringp(stem) && stem != "" then
    strcat(stem "_" filmName suffix ".art")
  else
    strcat(filmName suffix ".art")
  )
)

procedure( _abcArtGenFilmTargetPath(outDir filmName stem suffix zctrlSubdir)
  let( (fn subDir)
    fn = _abcArtGenFilmFileName(stem filmName suffix)
    if( stringp(zctrlSubdir) && _abcTrim(zctrlSubdir) != "" && _abcArtGenIsZCtrlFilm(filmName) then
      subDir = _abcJoinPath(outDir _abcTrim(zctrlSubdir))
      _abcJoinPath(subDir fn)
    else
      _abcJoinPath(outDir fn)
    )
  )
)

procedure( _abcArtGenStashTargets(outDir targets)
  let( (stashed target stashPath idx)
    stashed = nil
    idx = 0
    foreach( target targets
      when( isFile(target)
        idx++
        stashPath = _abcJoinPath(outDir sprintf(nil "__abc_art_prev_%d__.tmp" idx))
        _abcRemoveFileSafe(stashPath)
        when( renameFile(target stashPath)
          stashed = cons(list(target stashPath) stashed)
        )
      )
    )
    reverse(stashed)
  )
)

procedure( _abcArtGenFinalizeStash(stashedTargets)
  let( (pair target stashPath)
    foreach( pair stashedTargets
      target = car(pair)
      stashPath = cadr(pair)
      when( isFile(stashPath)
        if( isFile(target) then
          ; Fresh file was written; promote stashed previous file to ,1 backup
          let( (bakPath)
            bakPath = strcat(target ",1")
            _abcRemoveFileSafe(bakPath)
            unless( renameFile(stashPath bakPath)
              _abcRemoveFileSafe(stashPath)
            )
          )
        else
          ; Artwork failed to write target; restore previous file so nothing is lost
          renameFile(stashPath target)
        )
      )
    )
  )
)

procedure( _abcArtGenHasSlotLegendFilm(films)
  let( (found f)
    found = nil
    foreach( f films
      when( stringp(f) && pcreMatchp("^NCLEGEND-SLOTS" upperCase(_abcTrim(f)))
        found = t
      )
    )
    found
  )
)

procedure( _abcArtGenStageNcParam(outDir brdDir films)
  let( (outNcParam brdNcParam defaultOutNcParam srcPath port ok)
    outNcParam = _abcJoinPath(outDir "nc_param.txt")
    if( isFile(outNcParam) then
      nil
    else
      brdNcParam = _abcJoinPath(brdDir "nc_param.txt")
      defaultOutNcParam = _abcJoinPath(_abcJoinPath(brdDir "output") "nc_param.txt")
      srcPath = cond(
        (isFile(brdNcParam) brdNcParam)
        (isFile(defaultOutNcParam) defaultOutNcParam)
        (t nil)
      )
      cond(
        (srcPath
          if( _abcCopyFile(srcPath outNcParam) then outNcParam else nil )
        )
        (_abcArtGenHasSlotLegendFilm(films)
          port = outfile(outNcParam "w")
          if( !port then
            nil
          else
            ok = unwindProtect(
              progn(
                fprintf(port "DRILLING               LAYER-PAIR\n")
                fprintf(port "SEPARATE_SLOT          YES\n")
                t
              )
              when( port
                close(port)
                port = nil
              )
            )
            if( ok && isFile(outNcParam) then outNcParam else nil )
          )
        )
        (t nil)
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Core Artwork Generator Runner (Decoupled Headless + Interactive API)
;-----------------------------------------------------------------------------

procedure( abcArtworkGenRun(@key (outputDir nil) (prefix nil) (zctrlSubdir nil) (interactive nil))
  let( (design dirCheck brdDir outDir cleanSubdir stem stemCheck
        outArtParam defaultOutArtParam brdArtParam artParamSrc films
        filmsOk paramOk failReasons
        msg popupMsg filmArgs cmdFmt batchRes
        suffix targetFiles stashedTargets origArtPrefix needTempRename effectivePropPrefix
        propChanged addRes statusOk hasWarnings logHint stagedNcParam
        generatedFiles generatedFullPaths missingFiles emptyFiles
        f fn srcFile artFile zctrlDir errors warnings errMsg warnMsg ok finished)

    _abcResetLastResult("artwork_gen")
    errors = nil
    warnings = nil
    design = axlDBGetDesign()
    dirCheck = _abcValidateOutputDir(outputDir)
    cleanSubdir = _abcTrim(zctrlSubdir)

    cond(
      (!design
        errMsg = "AB-Consult Artwork Generator Error: no active design open."
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm("No active design open." 'error)
        )
        _abcRecordLastResult("artwork_gen" nil ?errors list(errMsg))
      )
      (!car(dirCheck)
        errMsg = sprintf(nil "AB-Consult Artwork Generator Error: %s" cadr(dirCheck))
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm(cadr(dirCheck) 'error)
        )
        _abcRecordLastResult("artwork_gen" nil ?errors list(errMsg))
      )
      (t
        axlDBRefreshId(nil)
        design = axlDBGetDesign()

        brdDir = _abcGetBrdDir()
        outDir = _abcResolveToolOutputDir(outputDir "artwork_gen" brdDir)
        stem = _abcResolveToolPrefix(prefix "artwork_gen" nil design ?emptyFallback nil)
        stemCheck = if( null(stem) then
          list(t nil)
        else
          _abcValidateStem(stem ?allowDot t ?allowPercent t)
        )

        if( !car(stemCheck) then
          errMsg = sprintf(nil "AB-Consult Artwork Generator Error: %s" cadr(stemCheck))
          axlMsgPut("%s" errMsg)
          when( interactive
            axlUIConfirm(cadr(stemCheck) 'error)
          )
          _abcRecordLastResult("artwork_gen" nil ?outputDir outDir ?errors list(errMsg))
        else
          ; Artwork prerequisites (films + art_param.txt)
          outArtParam = _abcJoinPath(outDir "art_param.txt")
          defaultOutArtParam = _abcJoinPath(_abcJoinPath(brdDir "output") "art_param.txt")
          brdArtParam = _abcJoinPath(brdDir "art_param.txt")
          artParamSrc = cond(
            (isFile(outArtParam) outArtParam)
            (isFile(defaultOutArtParam) defaultOutArtParam)
            (isFile(brdArtParam) brdArtParam)
            (t nil)
          )
          films = _abcArtGenGetArtworkFilms()
          filmsOk = (films && length(films) > 0)
          paramOk = (stringp(artParamSrc) && artParamSrc != "")

          failReasons = nil
          unless( filmsOk
            failReasons = cons("- No artwork-domain films configured (run Artwork Setup first)" failReasons)
          )
          unless( paramOk
            failReasons = cons(sprintf(nil "- Missing art_param.txt in %s, %s, or %s (run Artwork Setup first)" outDir _abcJoinPath(brdDir "output") brdDir) failReasons)
          )
          failReasons = reverse(failReasons)

          if( failReasons then
            axlMsgPut("AB-Consult Artwork Generator ABORTED: prerequisite check failed; zero Gerber files generated.")
            foreach( errMsg failReasons
              axlMsgPut("  %s" errMsg)
            )
            when( interactive
              popupMsg = strcat(
                "Artwork generation aborted:\n\n"
                buildString(failReasons "\n")
              )
              axlUIConfirm(popupMsg 'error)
            )
            _abcRecordLastResult("artwork_gen" nil ?outputDir outDir ?stem (if stem then stem else "") ?errors failReasons)
          else
            if( !_abcEnsureDir(outDir) then
              msg = sprintf(nil "AB-Consult Artwork Generator Error: could not create output directory %s." outDir)
              axlMsgPut("%s" msg)
              when( interactive
                axlUIConfirm(msg 'error)
              )
              _abcRecordLastResult("artwork_gen" nil ?outputDir outDir ?stem (if stem then stem else "") ?errors list(msg))
            else
              if( artParamSrc != outArtParam && !_abcCopyFile(artParamSrc outArtParam) then
                msg = sprintf(nil "AB-Consult Artwork Generator Error: failed to copy %s to %s." artParamSrc outArtParam)
                axlMsgPut("%s" msg)
                when( interactive
                  axlUIConfirm(msg 'error)
                )
                _abcRecordLastResult("artwork_gen" nil ?outputDir outDir ?stem (if stem then stem else "") ?errors list(msg))
              else
                suffix = _abcArtGenGetEffectiveSuffix(design)
                targetFiles = mapcar(
                  lambda((f) _abcArtGenFilmTargetPath(outDir f stem suffix cleanSubdir))
                  films
                )

                ; Stash pre-existing targets to guarantee zero stale-file masking
                stashedTargets = _abcArtGenStashTargets(outDir targetFiles)

                origArtPrefix = _abcGetArtworkPrefix(design)
                needTempRename = if( stringp(stem) && nindex(stem "%") then t else nil )
                effectivePropPrefix = cond(
                  (needTempRename "__abc_art_tmp__")
                  (stringp(stem) && stem != "" strcat(stem "_"))
                  (t nil)
                )
                propChanged = (effectivePropPrefix != origArtPrefix)

                filmArgs = mapcar(lambda((fname) sprintf(nil "-f \"%s\"" _abcEscapePercent(fname))) films)
                cmdFmt = strcat("artwork -$ " buildString(filmArgs " ") " %s")
                finished = nil
                stagedNcParam = nil

                unwindProtect(
                  progn(
                    stagedNcParam = _abcArtGenStageNcParam(outDir brdDir films)
                    if( propChanged then
                      if( effectivePropPrefix then
                        addRes = axlDBAddProp(design list("ARTWORK_PREFIX" effectivePropPrefix))
                      else
                        axlDBDeleteProp(design list("ARTWORK_PREFIX"))
                        addRes = list(t nil)
                      )
                      axlDBRefreshId(design)
                      if( !(addRes && car(addRes)) then
                        errMsg = sprintf(nil "AB-Consult Artwork Generator Error: failed to set temporary ARTWORK_PREFIX=%L." effectivePropPrefix)
                        axlMsgPut("%s" errMsg)
                        errors = cons(errMsg errors)
                        batchRes = nil
                      else
                        batchRes = _abcRunInOutputDir(brdDir outDir
                          lambda( ()
                            axlRunBatchDBProgram(
                              "artwork"
                              cmdFmt
                              ?logfile "photoplot"
                              ?startMsg "AB-Consult Artwork Generator"
                              ?reloadDB nil
                              ?noUnload nil
                              ?noLogview t
                              ?warnProgram t
                            )
                          )
                        )
                      )
                    else
                      batchRes = _abcRunInOutputDir(brdDir outDir
                        lambda( ()
                          axlRunBatchDBProgram(
                            "artwork"
                            cmdFmt
                            ?logfile "photoplot"
                            ?startMsg "AB-Consult Artwork Generator"
                            ?reloadDB nil
                            ?noUnload nil
                            ?noLogview t
                            ?warnProgram t
                          )
                        )
                      )
                    )

                    statusOk = (batchRes == t || batchRes == 0 || batchRes == 1)
                    hasWarnings = (batchRes == 1)

                    ; Move/rename temp-% or Z-CTRL_* routed files to final targets
                    when( statusOk
                      foreach( f films
                        srcFile = if( needTempRename then
                          _abcJoinPath(outDir strcat("__abc_art_tmp__" f suffix ".art"))
                        else
                          _abcJoinPath(outDir _abcArtGenFilmFileName(stem f suffix))
                        )
                        artFile = _abcArtGenFilmTargetPath(outDir f stem suffix cleanSubdir)
                        when( srcFile != artFile && isFile(srcFile)
                          when( cleanSubdir != "" && _abcArtGenIsZCtrlFilm(f)
                            zctrlDir = _abcJoinPath(outDir cleanSubdir)
                            _abcEnsureDir(zctrlDir)
                          )
                          unless( _abcBackupAndPlaceFile(srcFile artFile)
                            errMsg = sprintf(nil "Failed to move %s -> %s" srcFile artFile)
                            errors = cons(errMsg errors)
                          )
                        )
                      )
                    )
                    finished = t
                  )
                  progn(
                    when( stagedNcParam
                      _abcRemoveFileSafe(stagedNcParam)
                    )
                    when( needTempRename
                      foreach( f films
                        _abcRemoveFileSafe(_abcJoinPath(outDir strcat("__abc_art_tmp__" f suffix ".art")))
                      )
                    )
                    when( propChanged
                      if( origArtPrefix then
                        axlDBAddProp(design list("ARTWORK_PREFIX" origArtPrefix))
                      else
                        axlDBDeleteProp(design list("ARTWORK_PREFIX"))
                      )
                      axlDBRefreshId(design)
                    )
                    unless( finished
                      when( stashedTargets
                        _abcArtGenFinalizeStash(stashedTargets)
                      )
                    )
                  )
                )

                logHint = _abcResolveLogPath(brdDir "photoplot.log" outDir)

                ; Verify freshly produced .art files BEFORE finalizing stashed backups
                generatedFiles = nil
                generatedFullPaths = nil
                missingFiles = nil
                emptyFiles = nil
                foreach( f films
                  fn = _abcArtGenFilmFileName(stem f suffix)
                  artFile = _abcArtGenFilmTargetPath(outDir f stem suffix cleanSubdir)
                  cond(
                    (!isFile(artFile)
                      missingFiles = cons(fn missingFiles)
                    )
                    (fileLength(artFile) <= 0
                      emptyFiles = cons(fn emptyFiles)
                    )
                    (t
                      generatedFiles = cons(fn generatedFiles)
                      generatedFullPaths = cons(artFile generatedFullPaths)
                    )
                  )
                )
                generatedFiles = reverse(generatedFiles)
                generatedFullPaths = reverse(generatedFullPaths)
                missingFiles = reverse(missingFiles)
                emptyFiles = reverse(emptyFiles)

                ; Restore stashed files for missing targets, or promote to ,1 for fresh targets
                _abcArtGenFinalizeStash(stashedTargets)

                ok = (statusOk && null(errors) && null(missingFiles) && null(emptyFiles) && generatedFullPaths)

                when( hasWarnings
                  warnMsg = sprintf(nil "artwork exited with warnings (status=1) — review %s" logHint)
                  warnings = cons(warnMsg warnings)
                )
                when( missingFiles
                  errMsg = sprintf(nil "Expected .art file(s) not generated: %s" buildString(missingFiles ", "))
                  errors = cons(errMsg errors)
                )
                when( emptyFiles
                  errMsg = sprintf(nil "Generated .art file(s) are 0 bytes: %s" buildString(emptyFiles ", "))
                  errors = cons(errMsg errors)
                )
                unless( statusOk
                  errMsg = sprintf(nil "'artwork' failed (exit status=%L). See %s." batchRes logHint)
                  errors = cons(errMsg errors)
                )

                warnings = reverse(warnings)
                errors = reverse(errors)

                if( !ok then
                  axlMsgPut("AB-Consult Artwork Generator Error: Gerber generation failed (status=%L). See %s." batchRes logHint)
                  when( missingFiles
                    axlMsgPut("  Missing .art file(s): %s" buildString(missingFiles ", "))
                  )
                  when( emptyFiles
                    axlMsgPut("  Empty (0-byte) .art file(s): %s" buildString(emptyFiles ", "))
                  )
                  when( interactive
                    axlUIConfirm(sprintf(nil "Artwork Gerber generation failed (status=%L).\nCheck %s for details." batchRes logHint) 'error)
                  )
                  _abcRecordLastResult("artwork_gen" nil
                    ?outputDir outDir
                    ?stem (if stem then stem else "")
                    ?generatedFiles generatedFullPaths
                    ?warnings warnings
                    ?errors errors
                    ?details list(nil 'filmCount length(films) 'zctrlSubdir (if cleanSubdir != "" then cleanSubdir else nil) 'missingFiles missingFiles 'emptyFiles emptyFiles 'logPath logHint 'batchStatus batchRes)
                  )
                else
                  if( hasWarnings then
                    axlMsgPut("AB-Consult Artwork Generator complete (with warnings — review %s)" logHint)
                  else
                    axlMsgPut("AB-Consult Artwork Generator complete")
                  )
                  axlMsgPut("  Output directory: %s" outDir)
                  axlMsgPut("  Prefix: %s" if( stem then stem else "(none)" ))
                  axlMsgPut("  Generated .art files (%d of %d): %s"
                    length(generatedFiles) length(films) buildString(generatedFiles ", "))
                  when( suffix != ""
                    axlMsgPut("  Filename suffix: %L" suffix)
                  )
                  axlMsgPut("  Note: .brd file was not modified or auto-saved.")
                  _abcRecordLastResult("artwork_gen" t
                    ?outputDir outDir
                    ?stem (if stem then stem else "")
                    ?generatedFiles generatedFullPaths
                    ?warnings warnings
                    ?details list(nil 'filmCount length(films) 'zctrlSubdir (if cleanSubdir != "" then cleanSubdir else nil) 'logPath logHint 'batchStatus batchRes)
                  )
                )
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

procedure( _abcArtGenMainFormCB(fw)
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
          fw->abcPrefix = pfx
          fw->abcOutputDir = oDir
          fw->abcAction = if( fw->curField == "save_btn" then 'save else 'save_run )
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

procedure( _abcArtGenShowMainForm()
  let( (design brdDir defaultStem defaultOutDir formSym fw action pfx oDir relOut runOk)
    design = axlDBGetDesign()
    if( !design then
      axlMsgPut("AB-Consult Artwork Generator Error: no active design open.")
      axlUIConfirm("No active design open." 'error)
      _abcResetLastResult("artwork_gen")
      _abcRecordLastResult("artwork_gen" nil ?errors list("No active design open."))
      nil
    else
      brdDir = _abcGetBrdDir()
      defaultStem = _abcGetUiInitialPrefix("artwork_gen" nil design)
      defaultOutDir = _abcResolveToolOutputDir(nil "artwork_gen" brdDir)
      formSym = gensym('_abcArtGenMainForm)
      set(formSym nil)
      fw = axlFormCreate(
        formSym
        list("abc_art_gen_main" _abcArtGenMainFormDefn)
        '("center" "block" "msglines" 0)
        '_abcArtGenMainFormCB
        t
        nil
      )
      if( !fw then
        nil
      else
        fw->abcAction = nil
        axlFormSetField(fw "prefix" defaultStem)
        axlFormSetField(fw "output_dir" defaultOutDir)

        axlFormDisplay(fw)
        axlUIWBlock(fw)

        action = fw->abcAction
        pfx    = fw->abcPrefix
        oDir   = fw->abcOutputDir
        set(formSym nil)

        cond(
          (action == 'save || action == 'save_run
            relOut = _abcToRelativeOutputDir(oDir brdDir)
            _abcSetSectionSettings("artwork_gen" list(
              list("prefix" pfx)
              list("output_dir" relOut)
            ))
            if( action == 'save then
              axlMsgPut("AB-Consult Artwork Generator: settings saved to ABC_SETTINGS (remember to save .brd).")
              t
            else
              runOk = abcArtworkGenRun(
                ?outputDir oDir
                ?prefix pfx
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

procedure( abcArtworkGenCmd(@rest args)
  let( (parsed)
    parsed = _abcParseCliArgs(args)
    cond(
      (!parsed->ok
        _abcResetLastResult("artwork_gen")
        _abcRecordLastResult("artwork_gen" nil ?errors list(parsed->errMsg))
        axlMsgPut("AB-Consult Artwork Generator Error: %s" parsed->errMsg)
        nil
      )
      (parsed->interactive
        _abcArtGenShowMainForm()
      )
      (t
        abcArtworkGenRun(
          ?outputDir (if parsed->hasOutputDir then parsed->outputDir else nil)
          ?prefix (if parsed->hasPrefix then parsed->prefix else nil)
          ?interactive nil
        )
      )
    )
  )
)

axlCmdRegister("abc_artwork_gen" 'abcArtworkGenCmd ?cmdType "general")
