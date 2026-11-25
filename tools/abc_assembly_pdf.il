;=============================================================================
; AB-Consult - Assembly PDF Generator for Cadence PCB Editor 23.1
; Exports a single merged Assembly PDF (<pcbaStem>_assembly.pdf) via Cadence
; pdf_out, using Assembly_top (unmirrored) and Assembly_bot (temporarily
; mirrored in memory and restored in unwindProtect). Never auto-saves .brd.
;=============================================================================

;-----------------------------------------------------------------------------
; Inline Form Definition (finline.il rules)
; Rules (Cadence SPB 23.1 finline.il):
;   - Every non-blank line must contain a tab character
;   - Escape double quotes with \"
;   - Escape or avoid parentheses ()
;-----------------------------------------------------------------------------

_abcAsmPdfMainFormDefn = '("
	FILE_TYPE=FORM_DEFN VERSION=2
	FORM
	FIXED
	PORT 64 31
	HEADER \"AB-Consult - Assembly PDF\"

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

	GROUP \"Assembly Films\"
	GLOC 2 8
	GSIZE 60 6
	ENDGROUP

	FIELD inc_top
	FLOC 4 10
	CHECKLIST \"Assembly_top - Unmirrored\"
	ENDFIELD

	FIELD inc_bot
	FLOC 4 12
	CHECKLIST \"Assembly_bot - Mirrored\"
	ENDFIELD

	GROUP \"Page Setup - mm, 20 mm margins, B/W, Comp Tree\"
	GLOC 2 15
	GSIZE 60 9
	ENDGROUP

	TEXT \"Paper Size:\"
	FLOC 4 17
	ENDTEXT

	FIELD paper_a3
	FLOC 18 17
	CHECKLIST \"A3\" \"paper_grp\"
	ENDFIELD

	FIELD paper_a4
	FLOC 30 17
	CHECKLIST \"A4\" \"paper_grp\"
	ENDFIELD

	TEXT \"Orientation:\"
	FLOC 4 19
	ENDTEXT

	FIELD orient_land
	FLOC 18 19
	CHECKLIST \"Landscape\" \"orient_grp\"
	ENDFIELD

	FIELD orient_port
	FLOC 30 19
	CHECKLIST \"Portrait\" \"orient_grp\"
	ENDFIELD

	TEXT \"Scaling:\"
	FLOC 4 21
	ENDTEXT

	FIELD scale_mode_factor
	FLOC 18 21
	CHECKLIST \"Scale factor:\" \"scale_grp\"
	ENDFIELD

	FIELD scale_factor
	FLOC 33 21
	STRFILLIN 8 16
	ENDFIELD

	FIELD scale_mode_fit
	FLOC 45 21
	CHECKLIST \"Fit to page\" \"scale_grp\"
	ENDFIELD

	FIELD open_pdf
	FLOC 4 25
	CHECKLIST \"Open PDF after export\"
	ENDFIELD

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
; Parameter Normalization & Page Setup Helpers
;-----------------------------------------------------------------------------

procedure( _abcAsmPdfNormalizePaperSize(raw)
  let( (s)
    s = upperCase(_abcTrim(raw))
    cond(
      (s == "" || s == "A3" "A3")
      (s == "A4" "A4")
      (t nil)
    )
  )
)

procedure( _abcAsmPdfNormalizeOrientation(raw)
  let( (s)
    s = lowerCase(_abcTrim(raw))
    cond(
      (s == "" || s == "landscape" "landscape")
      (s == "portrait" "portrait")
      (t nil)
    )
  )
)

procedure( _abcAsmPdfNormalizeScaleMode(raw)
  let( (s)
    s = lowerCase(_abcTrim(raw))
    cond(
      (s == "" || s == "scale" || s == "factor" "scale")
      (s == "fit" || s == "fit_page" || s == "fitpage" "fit")
      (t nil)
    )
  )
)

procedure( _abcAsmPdfPaperDimsMm(paperSize)
  if( paperSize == "A4" then
    list(210.0 297.0)
  else
    list(297.0 420.0)
  )
)

procedure( _abcAsmPdfWriteConfig(cfgPath paperSize orientation scaleMode scaleFactor)
  let( (dims wMm hMm port ok)
    dims = _abcAsmPdfPaperDimsMm(paperSize)
    wMm = car(dims)
    hMm = cadr(dims)
    ok = nil
    port = outfile(cfgPath "w")
    when( port
      unwindProtect(
        progn(
          fprintf(port "page_setup/unit=Millimeter\n")
          fprintf(port "page_setup/paper_size_width=%.3f\n" wMm)
          fprintf(port "page_setup/paper_size_height=%.3f\n" hMm)
          fprintf(port "page_setup/margin_left=20.000\n")
          fprintf(port "page_setup/margin_right=20.000\n")
          fprintf(port "page_setup/margin_top=20.000\n")
          fprintf(port "page_setup/margin_bottom=20.000\n")
          if( scaleMode == "fit" then
            fprintf(port "page_setup/scale_factor=fit_page\n")
          else
            fprintf(port "page_setup/scale_factor=%.3f\n" float(scaleFactor))
          )
          fprintf(port "page_setup/orientation=%s\n" orientation)
          ok = t
        )
        close(port)
      )
    )
    ok && isFile(cfgPath)
  )
)

;-----------------------------------------------------------------------------
; Film Lookup, Snapshot & Temporary Mirroring Helpers
;-----------------------------------------------------------------------------

procedure( _abcAsmPdfFindFilmName(targetName)
  let( (grp members want found m)
    grp = axlGetParam("artwork")
    members = if( grp && grp->groupMembers then grp->groupMembers else nil )
    want = lowerCase(targetName)
    found = nil
    foreach( m members
      when( !found && stringp(m) && lowerCase(m) == want
        found = m
      )
    )
    found
  )
)

procedure( _abcAsmPdfSnapshotFilm(filmName)
  let( (fObj off doms)
    fObj = axlGetParam(strcat("artwork:" filmName))
    if( !fObj then
      nil
    else
      off = fObj->offset
      doms = if( fObj->domains then
        mapcar(lambda((d) if( stringp(d) then stringToSymbol(lowerCase(d)) else d )) fObj->domains)
      else
        '(ipc2581 pdf artwork visibility)
      )
      list(nil
        'name filmName
        'negative fObj->negative
        'undefineLineWidth fObj->undefineLineWidth
        'sequence fObj->sequence
        'rotation fObj->rotation
        'xOffset (if off && car(off) then float(car(off)) else 0.0)
        'yOffset (if off && cadr(off) then float(cadr(off)) else 0.0)
        'shapeBoundingBox fObj->shapeBoundingBox
        'mirrored fObj->mirrored
        'fullContact fObj->fullContact
        'suppressUnconnectPads fObj->suppressUnconnectPads
        'drawMissingPadApertures fObj->drawMissingPadApertures
        'useApertureRotation fObj->useApertureRotation
        'suppressShapeFill fObj->suppressShapeFill
        'vectorBasedPad fObj->vectorBasedPad
        'drawHolesOnly fObj->drawHolesOnly
        'domains doms
        'ipc2581 (if fObj->ipc2581 then copy(fObj->ipc2581) else '())
        'layers (if fObj->groupMembers then copy(fObj->groupMembers) else nil)
      )
    )
  )
)

procedure( _abcAsmPdfApplyFilmSnapshot(snap mirroredVal)
  let( (res)
    res = errset(
      axlFilmCreate(snap->name
        ?negative snap->negative
        ?undefineLineWidth snap->undefineLineWidth
        ?sequence snap->sequence
        ?rotation snap->rotation
        ?xOffset snap->xOffset
        ?yOffset snap->yOffset
        ?shapeBoundingBox snap->shapeBoundingBox
        ?mirrored mirroredVal
        ?fullContact snap->fullContact
        ?suppressUnconnectPads snap->suppressUnconnectPads
        ?drawMissingPadApertures snap->drawMissingPadApertures
        ?useApertureRotation snap->useApertureRotation
        ?suppressShapeFill snap->suppressShapeFill
        ?vectorBasedPad snap->vectorBasedPad
        ?drawHolesOnly snap->drawHolesOnly
        ?domains snap->domains
        ?ipc2581 snap->ipc2581
        ?layers snap->layers
      )
      nil
    )
    if( res && car(res) then t else nil )
  )
)

;-----------------------------------------------------------------------------
; Temp PDF Discovery, Cleanup & Structural Verification
;-----------------------------------------------------------------------------

procedure( _abcAsmPdfFindTempPdf(outDir tmpBase)
  let( (direct files want entry low found)
    direct = _abcJoinPath(outDir strcat(tmpBase ".pdf"))
    if( isFile(direct) then
      direct
    else
      files = getDirFiles(outDir)
      want = lowerCase(tmpBase)
      found = nil
      foreach( entry files
        when( !found && stringp(entry)
          low = lowerCase(entry)
          when( nindex(low want) && pcreMatchp("\\.pdf$" low)
            found = _abcJoinPath(outDir entry)
          )
        )
      )
      found
    )
  )
)

procedure( _abcAsmPdfCleanupTempFiles(outDir tmpBase cfgPath)
  let( (files want entry low)
    _abcRemoveFileSafe(cfgPath)
    when( stringp(outDir) && isDir(outDir)
      files = getDirFiles(outDir)
      want = lowerCase(tmpBase)
      foreach( entry files
        when( stringp(entry)
          low = lowerCase(entry)
          when( nindex(low want)
            _abcRemoveFileSafe(_abcJoinPath(outDir entry))
          )
        )
      )
    )
  )
)

procedure( _abcAsmPdfVerifyOutputFile(pdfPath)
  let( (inPort line firstLine hasHeader hasEof fSize ok errMsg)
    ok = nil
    errMsg = nil
    fSize = 0
    cond(
      (!stringp(pdfPath) || !isFile(pdfPath)
        errMsg = "Generated Assembly PDF file was not created by pdf_out."
      )
      ((fSize = fileLength(pdfPath)) <= 0
        errMsg = sprintf(nil "Generated Assembly PDF file is 0 bytes: %s" pdfPath)
      )
      (t
        inPort = infile(pdfPath)
        if( !inPort then
          errMsg = sprintf(nil "Could not open generated PDF for verification: %s" pdfPath)
        else
          firstLine = nil
          hasHeader = nil
          hasEof = nil
          unwindProtect(
            while( gets(line inPort)
              unless( firstLine
                firstLine = line
                when( strlen(line) >= 5 && substring(line 1 5) == "%PDF-"
                  hasHeader = t
                )
              )
              when( nindex(line "%%EOF")
                hasEof = t
              )
            )
            close(inPort)
          )
          cond(
            (!hasHeader
              errMsg = "Generated Assembly PDF is missing '%PDF-' header."
            )
            (!hasEof
              errMsg = "Generated Assembly PDF is missing '%%EOF' trailer."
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
      'pdfBytes fSize
    )
  )
)

;-----------------------------------------------------------------------------
; Core Assembly PDF Runner (Decoupled Headless + Interactive API)
;-----------------------------------------------------------------------------

procedure( abcAssemblyPdfRun(@key (prefix nil) (pcbaNumber nil) (outputDir nil)
                                  (includeTop t) (includeBot t)
                                  (paperSize "A3") (orientation "landscape")
                                  (scaleMode "scale") (scaleFactor 1.0)
                                  (openAfter nil) (interactive nil))
  let( (design dirCheck pSize orient sMode sFac
        topFilm botFilm selectedFilms missingReq
        brdDir outDir rawPfx stem stemCheck
        tmpBase tmpCfgPath targetPath
        botSnap botWasMirrored botToggled
        cmdParts fName cmdFmt
        batchRes statusOk foundTmpPdf verifyRes placedOk logPath
        warnings errors errMsg ok details)

    _abcResetLastResult("assembly_pdf")
    warnings = nil
    errors = nil
    design = axlDBGetDesign()
    dirCheck = _abcValidateOutputDir(outputDir)
    pSize = _abcAsmPdfNormalizePaperSize(paperSize)
    orient = _abcAsmPdfNormalizeOrientation(orientation)
    sMode = _abcAsmPdfNormalizeScaleMode(scaleMode)
    sFac = _abcParseFloat(scaleFactor)

    cond(
      (!design
        errMsg = "AB-Consult Assembly PDF Error: no active design open."
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm("No active design open." 'error)
        )
        _abcRecordLastResult("assembly_pdf" nil ?errors list(errMsg))
      )
      (!car(dirCheck)
        errMsg = sprintf(nil "AB-Consult Assembly PDF Error: %s" cadr(dirCheck))
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm(cadr(dirCheck) 'error)
        )
        _abcRecordLastResult("assembly_pdf" nil ?errors list(errMsg))
      )
      (!pSize
        errMsg = sprintf(nil "AB-Consult Assembly PDF Error: invalid paperSize %L (expected \"A3\" or \"A4\")." paperSize)
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm(errMsg 'error)
        )
        _abcRecordLastResult("assembly_pdf" nil ?errors list(errMsg))
      )
      (!orient
        errMsg = sprintf(nil "AB-Consult Assembly PDF Error: invalid orientation %L (expected \"landscape\" or \"portrait\")." orientation)
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm(errMsg 'error)
        )
        _abcRecordLastResult("assembly_pdf" nil ?errors list(errMsg))
      )
      (!sMode
        errMsg = sprintf(nil "AB-Consult Assembly PDF Error: invalid scaleMode %L (expected \"scale\" or \"fit\")." scaleMode)
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm(errMsg 'error)
        )
        _abcRecordLastResult("assembly_pdf" nil ?errors list(errMsg))
      )
      (sMode == "scale" && (null(sFac) || sFac <= 0.0)
        errMsg = sprintf(nil "AB-Consult Assembly PDF Error: scaleFactor must be > 0 (got %L)." scaleFactor)
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm(errMsg 'error)
        )
        _abcRecordLastResult("assembly_pdf" nil ?errors list(errMsg))
      )
      (!includeTop && !includeBot
        errMsg = "AB-Consult Assembly PDF Error: at least one assembly film (Assembly_top or Assembly_bot) must be selected."
        axlMsgPut("%s" errMsg)
        when( interactive
          axlUIConfirm("Select at least one assembly film (Assembly_top or Assembly_bot)." 'error)
        )
        _abcRecordLastResult("assembly_pdf" nil ?errors list(errMsg))
      )
      (t
        axlDBRefreshId(nil)
        design = axlDBGetDesign()
        brdDir = _abcGetBrdDir()
        outDir = _abcResolveToolOutputDir(outputDir "assembly_pdf" brdDir)
        rawPfx = if( stringp(prefix) then prefix else pcbaNumber )
        stem = _abcResolveToolPrefix(rawPfx "assembly_pdf" t design ?emptyFallback nil)
        stemCheck = if( null(stem) then
          list(t nil)
        else
          _abcValidateStem(stem ?allowDot t ?allowPercent t)
        )

        topFilm = _abcAsmPdfFindFilmName("Assembly_top")
        botFilm = _abcAsmPdfFindFilmName("Assembly_bot")

        selectedFilms = nil
        missingReq = nil
        when( includeTop
          if( topFilm then
            selectedFilms = append1(selectedFilms topFilm)
          else
            missingReq = append1(missingReq "Assembly_top")
          )
        )
        when( includeBot
          if( botFilm then
            selectedFilms = append1(selectedFilms botFilm)
          else
            missingReq = append1(missingReq "Assembly_bot")
          )
        )

        cond(
          (!car(stemCheck)
            errMsg = sprintf(nil "AB-Consult Assembly PDF Error: %s" cadr(stemCheck))
            axlMsgPut("%s" errMsg)
            when( interactive
              axlUIConfirm(cadr(stemCheck) 'error)
            )
            _abcRecordLastResult("assembly_pdf" nil ?outputDir outDir ?errors list(errMsg))
          )
          (!topFilm && !botFilm
            errMsg = "AB-Consult Assembly PDF Error: neither Assembly_top nor Assembly_bot film exists on this board. Run Artwork Setup first."
            axlMsgPut("%s" errMsg)
            when( interactive
              axlUIConfirm("Neither Assembly_top nor Assembly_bot film exists on this board.\nRun Artwork Setup first." 'error)
            )
            _abcRecordLastResult("assembly_pdf" nil ?outputDir outDir ?stem stem ?errors list(errMsg))
          )
          (null(selectedFilms)
            errMsg = sprintf(nil "AB-Consult Assembly PDF Error: requested film(s) not found on board: %s." buildString(missingReq ", "))
            axlMsgPut("%s" errMsg)
            when( interactive
              axlUIConfirm(errMsg 'error)
            )
            _abcRecordLastResult("assembly_pdf" nil ?outputDir outDir ?stem stem ?errors list(errMsg))
          )
          (!_abcEnsureDir(outDir)
            errMsg = sprintf(nil "AB-Consult Assembly PDF Error: could not create output directory %s." outDir)
            axlMsgPut("%s" errMsg)
            when( interactive
              axlUIConfirm(errMsg 'error)
            )
            _abcRecordLastResult("assembly_pdf" nil ?outputDir outDir ?stem stem ?errors list(errMsg))
          )
          (t
            when( missingReq
              axlMsgPut("AB-Consult Assembly PDF Note: %s not found; exporting single-side PDF (%s)."
                buildString(missingReq ", ") buildString(selectedFilms ", "))
            )

            tmpBase = "__abc_asm_pdf_tmp__"
            tmpCfgPath = _abcJoinPath(outDir "__abc_asm_pdf_cfg__.txt")
            targetPath = _abcJoinPath(outDir if( stringp(stem) && stem != "" then strcat(stem "_assembly.pdf") else "assembly.pdf" ))

            _abcAsmPdfCleanupTempFiles(outDir tmpBase tmpCfgPath)

            if( !_abcAsmPdfWriteConfig(tmpCfgPath pSize orient sMode (if sFac then sFac else 1.0)) then
              errMsg = sprintf(nil "AB-Consult Assembly PDF Error: could not write temporary config file %s." tmpCfgPath)
              axlMsgPut("%s" errMsg)
              when( interactive
                axlUIConfirm(errMsg 'error)
              )
              _abcRecordLastResult("assembly_pdf" nil ?outputDir outDir ?stem stem ?errors list(errMsg))
            else
              botSnap = nil
              botWasMirrored = nil
              botToggled = nil
              batchRes = nil
              statusOk = nil
              foundTmpPdf = nil
              verifyRes = nil
              placedOk = nil

              unwindProtect(
                progn(
                  when( botFilm && member(botFilm selectedFilms)
                    botSnap = _abcAsmPdfSnapshotFilm(botFilm)
                    when( botSnap
                      botWasMirrored = if( botSnap->mirrored then t else nil )
                      unless( botWasMirrored
                        if( _abcAsmPdfApplyFilmSnapshot(botSnap t) then
                          botToggled = t
                        else
                          errors = cons(sprintf(nil "Failed to temporarily mirror film '%s'." botFilm) errors)
                        )
                      )
                    )
                  )

                  when( null(errors)
                    cmdParts = list(
                      "pdf_out" "%s" "-$"
                      "-r" "-U" "-g" "-a" "-m" "-B" "-C"
                      "-c" "__abc_asm_pdf_cfg__.txt"
                      "-o" tmpBase
                    )
                    foreach( fName selectedFilms
                      cmdParts = append1(cmdParts sprintf(nil "-f \"%s\"" _abcEscapePercent(fName)))
                    )
                    cmdFmt = buildString(cmdParts " ")

                    batchRes = _abcRunInOutputDir(brdDir outDir
                      lambda( ()
                        axlRunBatchDBProgram(
                          "pdf_out"
                          cmdFmt
                          ?logfile "pdf_out"
                          ?startMsg "AB-Consult Assembly PDF"
                          ?reloadDB nil
                          ?noUnload nil
                          ?noLogview t
                          ?warnProgram t
                        )
                      )
                    )
                    statusOk = (batchRes == t || batchRes == 0 || batchRes == 1)
                    when( statusOk
                      foundTmpPdf = _abcAsmPdfFindTempPdf(outDir tmpBase)
                      verifyRes = _abcAsmPdfVerifyOutputFile(foundTmpPdf)
                      when( verifyRes->ok
                        placedOk = _abcBackupAndPlaceFile(foundTmpPdf targetPath)
                        unless( placedOk
                          errors = cons(sprintf(nil "Failed to place generated PDF at %s" targetPath) errors)
                        )
                      )
                    )
                  )
                )
                progn(
                  when( botToggled && botSnap
                    _abcAsmPdfApplyFilmSnapshot(botSnap botWasMirrored)
                  )
                  _abcAsmPdfCleanupTempFiles(outDir tmpBase tmpCfgPath)
                )
              )

              logPath = _abcResolveLogPath(brdDir "pdf_out.log" outDir)
              when( null(errors) && !statusOk
                errors = cons(sprintf(nil "'pdf_out' failed (exit status=%L). See %s." batchRes logPath) errors)
              )
              when( statusOk && verifyRes && !verifyRes->ok
                errors = cons(verifyRes->errMsg errors)
              )
              errors = reverse(errors)

              ok = (statusOk && verifyRes && verifyRes->ok && placedOk && null(errors))

              details = list(nil
                'films selectedFilms
                'mirroredBot (if (botFilm && member(botFilm selectedFilms)) then t else nil)
                'paperSize pSize
                'orientation orient
                'scaleMode sMode
                'scaleFactor (if sMode == "scale" then float(sFac) else nil)
                'batchStatus batchRes
                'logPath logPath
                'pdfBytes (if verifyRes then verifyRes->pdfBytes else 0)
              )

              if( !ok then
                axlMsgPut("AB-Consult Assembly PDF Error: export failed (status=%L). See %s." batchRes logPath)
                foreach( errMsg errors
                  axlMsgPut("  - %s" errMsg)
                )
                when( interactive
                  axlUIConfirm(sprintf(nil "Assembly PDF export failed (status=%L).\nCheck %s for details." batchRes logPath) 'error)
                )
                _abcRecordLastResult("assembly_pdf" nil
                  ?outputDir outDir
                  ?stem stem
                  ?warnings warnings
                  ?errors errors
                  ?details details
                )
              else
                axlMsgPut("AB-Consult Assembly PDF complete")
                axlMsgPut("  Output file: %s (%d bytes)" targetPath verifyRes->pdfBytes)
                axlMsgPut("  Prefix: %s" if( stringp(stem) && stem != "" then stem else "(none)" ))
                axlMsgPut("  Films: %s%s" buildString(selectedFilms ", ")
                  if( botFilm && member(botFilm selectedFilms) then " (Assembly_bot mirrored)" else "" ))
                axlMsgPut("  Page Setup: %s %s, 20 mm margins, %s" pSize orient
                  if( sMode == "fit" then "Fit to page" else sprintf(nil "Scale %.3f" float(sFac)) ))
                axlMsgPut("  Note: .brd file was not modified or auto-saved.")

                when( interactive && openAfter && isCallable('axlPdfView)
                  axlPdfView(targetPath)
                )

                _abcRecordLastResult("assembly_pdf" t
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
)

;-----------------------------------------------------------------------------
; Inline Modal Form Callback & Launcher
;-----------------------------------------------------------------------------

procedure( _abcAsmPdfMainFormCB(fw)
  let( (pcba oDir normStem stemCheck dirCheck startDir picked
        incTop incBot sMode sFacRaw sFac errMsg)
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
      (fw->curField == "scale_mode_factor"
        axlFormSetFieldEditable(fw "scale_factor" t)
      )
      (fw->curField == "scale_mode_fit"
        axlFormSetFieldEditable(fw "scale_factor" nil)
      )
      (fw->curField == "save_btn" || fw->curField == "save_run_btn"
        pcba = _abcTrim(axlFormGetField(fw "prefix"))
        oDir = _abcTrim(axlFormGetField(fw "output_dir"))
        incTop = if( axlFormGetField(fw "inc_top") then t else nil )
        incBot = if( axlFormGetField(fw "inc_bot") then t else nil )
        sMode = if( axlFormGetField(fw "scale_mode_fit") then "fit" else "scale" )
        sFacRaw = _abcTrim(axlFormGetField(fw "scale_factor"))
        sFac = _abcParseFloat(sFacRaw)

        stemCheck = if( pcba == "" then
          list(t nil)
        else
          normStem = _abcNormalizeBaseStem(pcba)
          _abcValidateStem(normStem ?allowDot t ?allowPercent t)
        )
        dirCheck = _abcValidateOutputDir(oDir)

        errMsg = cond(
          (!car(stemCheck) cadr(stemCheck))
          (!car(dirCheck) cadr(dirCheck))
          (!incTop && !incBot "Select at least one assembly film (Assembly_top or Assembly_bot).")
          (sMode == "scale" && (null(sFac) || sFac <= 0.0) "Scale factor must be a positive number.")
          (t nil)
        )
        if( errMsg then
          axlUIConfirm(errMsg 'error)
        else
          fw->abcPcbaNumber  = pcba
          fw->abcOutputDir   = oDir
          fw->abcIncludeTop  = incTop
          fw->abcIncludeBot  = incBot
          fw->abcPaperSize   = if( axlFormGetField(fw "paper_a4") then "A4" else "A3" )
          fw->abcOrientation = if( axlFormGetField(fw "orient_port") then "portrait" else "landscape" )
          fw->abcScaleMode   = sMode
          fw->abcScaleFactor = if( sFac then sFac else 1.0 )
          fw->abcOpenAfter   = if( axlFormGetField(fw "open_pdf") then t else nil )
          fw->abcAction      = if( fw->curField == "save_btn" then 'save else 'save_run )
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

procedure( _abcAsmPdfShowMainForm()
  let( (design brdDir topFilm botFilm defaultPcba defaultOutDir
        savedTop savedBot savedPaper savedOrient savedScaleMode savedScaleFac savedOpen
        formSym fw action pcba oDir relOut incTop incBot pSize orient sMode sFac openAfter runOk)
    design = axlDBGetDesign()
    cond(
      (!design
        axlMsgPut("AB-Consult Assembly PDF Error: no active design open.")
        axlUIConfirm("No active design open." 'error)
        _abcResetLastResult("assembly_pdf")
        _abcRecordLastResult("assembly_pdf" nil ?errors list("No active design open."))
        nil
      )
      (t
        topFilm = _abcAsmPdfFindFilmName("Assembly_top")
        botFilm = _abcAsmPdfFindFilmName("Assembly_bot")
        if( !topFilm && !botFilm then
          axlMsgPut("AB-Consult Assembly PDF Error: neither Assembly_top nor Assembly_bot film exists on this board. Run Artwork Setup first.")
          axlUIConfirm("Neither Assembly_top nor Assembly_bot film exists on this board.\nRun Artwork Setup first." 'error)
          _abcResetLastResult("assembly_pdf")
          _abcRecordLastResult("assembly_pdf" nil ?errors list("Neither Assembly_top nor Assembly_bot film exists on this board."))
          nil
        else
          brdDir = _abcGetBrdDir()
          defaultPcba = _abcGetUiInitialPrefix("assembly_pdf" t design)
          defaultOutDir = _abcResolveToolOutputDir(nil "assembly_pdf" brdDir)
          savedTop = _abcGetBoolSetting("assembly_pdf" "include_top" t)
          savedBot = _abcGetBoolSetting("assembly_pdf" "include_bot" t)
          savedPaper = _abcAsmPdfNormalizePaperSize(_abcGetSetting("assembly_pdf" "paper_size" "A3"))
          unless( savedPaper savedPaper = "A3" )
          savedOrient = _abcAsmPdfNormalizeOrientation(_abcGetSetting("assembly_pdf" "orientation" "landscape"))
          unless( savedOrient savedOrient = "landscape" )
          savedScaleMode = _abcAsmPdfNormalizeScaleMode(_abcGetSetting("assembly_pdf" "scale_mode" "scale"))
          unless( savedScaleMode savedScaleMode = "scale" )
          savedScaleFac = _abcGetFloatSetting("assembly_pdf" "scale_factor" 1.0)
          when( !numberp(savedScaleFac) || savedScaleFac <= 0.0
            savedScaleFac = 1.0
          )
          savedOpen = _abcGetBoolSetting("assembly_pdf" "open_after" t)

          formSym = gensym('_abcAsmPdfMainForm)
          set(formSym nil)
          fw = axlFormCreate(
            formSym
            list("abc_assembly_pdf_main" _abcAsmPdfMainFormDefn)
            '("center" "block" "msglines" 0)
            '_abcAsmPdfMainFormCB
            t
            nil
          )
          if( !fw then
            nil
          else
            fw->abcAction = nil
            axlFormSetField(fw "prefix" defaultPcba)
            axlFormSetField(fw "output_dir" defaultOutDir)
            axlFormSetField(fw "inc_top" (if topFilm then savedTop else nil))
            axlFormSetField(fw "inc_bot" (if botFilm then savedBot else nil))
            unless( topFilm
              axlFormSetFieldEditable(fw "inc_top" nil)
            )
            unless( botFilm
              axlFormSetFieldEditable(fw "inc_bot" nil)
            )
            axlFormSetField(fw (if savedPaper == "A4" then "paper_a4" else "paper_a3") t)
            axlFormSetField(fw (if savedOrient == "portrait" then "orient_port" else "orient_land") t)
            axlFormSetField(fw (if savedScaleMode == "fit" then "scale_mode_fit" else "scale_mode_factor") t)
            axlFormSetField(fw "scale_factor" sprintf(nil "%g" savedScaleFac))
            axlFormSetFieldEditable(fw "scale_factor" (savedScaleMode != "fit"))
            axlFormSetField(fw "open_pdf" savedOpen)

            axlFormDisplay(fw)
            axlUIWBlock(fw)

            action    = fw->abcAction
            pcba      = fw->abcPcbaNumber
            oDir      = fw->abcOutputDir
            incTop    = fw->abcIncludeTop
            incBot    = fw->abcIncludeBot
            pSize     = fw->abcPaperSize
            orient    = fw->abcOrientation
            sMode     = fw->abcScaleMode
            sFac      = fw->abcScaleFactor
            openAfter = fw->abcOpenAfter
            set(formSym nil)

            cond(
              (action == 'save || action == 'save_run
                relOut = _abcToRelativeOutputDir(oDir brdDir)
                _abcSetSectionSettings("assembly_pdf" list(
                  list("prefix" pcba)
                  list("output_dir" relOut)
                  list("include_top" incTop)
                  list("include_bot" incBot)
                  list("paper_size" pSize)
                  list("orientation" orient)
                  list("scale_mode" sMode)
                  list("scale_factor" sFac)
                  list("open_after" openAfter)
                ))
                if( action == 'save then
                  axlMsgPut("AB-Consult Assembly PDF: settings saved to ABC_SETTINGS (remember to save .brd).")
                  t
                else
                  runOk = abcAssemblyPdfRun(
                    ?prefix pcba
                    ?outputDir oDir
                    ?includeTop incTop
                    ?includeBot incBot
                    ?paperSize pSize
                    ?orientation orient
                    ?scaleMode sMode
                    ?scaleFactor sFac
                    ?openAfter openAfter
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
  )
)

;-----------------------------------------------------------------------------
; Interactive / CLI Command Entry Point
;-----------------------------------------------------------------------------

procedure( abcAssemblyPdfCmd(@rest args)
  let( (parsed)
    parsed = _abcParseCliArgs(args)
    cond(
      (!parsed->ok
        _abcResetLastResult("assembly_pdf")
        _abcRecordLastResult("assembly_pdf" nil ?errors list(parsed->errMsg))
        axlMsgPut("AB-Consult Assembly PDF Error: %s" parsed->errMsg)
        nil
      )
      (parsed->interactive
        _abcAsmPdfShowMainForm()
      )
      (t
        abcAssemblyPdfRun(
          ?outputDir (if parsed->hasOutputDir then parsed->outputDir else nil)
          ?pcbaNumber (if parsed->hasPrefix then parsed->prefix else nil)
          ?openAfter nil
          ?interactive nil
        )
      )
    )
  )
)

axlCmdRegister("abc_assembly_pdf" 'abcAssemblyPdfCmd ?cmdType "general")
