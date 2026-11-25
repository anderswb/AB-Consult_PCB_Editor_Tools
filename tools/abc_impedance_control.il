;=============================================================================
; AB-Consult - Impedance Control Layers Tool for Cadence PCB Editor 23.1
; Generates non-conductor MANUFACTURING/Z-CTRL_<CSET>_L<NN> subclasses
; containing copies of routed clines from nets whose applied Physical CSet
; (PHYSICAL_CONSTRAINT_SET) matches ^Z[0-9]+.
;=============================================================================

;-----------------------------------------------------------------------------
; Name and Layer Helpers
;-----------------------------------------------------------------------------

procedure( _abcZCtrlIsMatchingName(ncName)
  stringp(ncName) && pcreMatchp("^Z[0-9]+" ncName)
)

procedure( _abcZCtrlSanitizeToken(ncName)
  let( (upper n i ch out)
    upper = upperCase(_abcTrim(ncName))
    n = strlen(upper)
    out = ""
    i = 1
    while( i <= n
      ch = substring(upper i 1)
      if( pcreMatchp("^[A-Z0-9_-]$" ch) then
        out = strcat(out ch)
      else
        out = strcat(out "_")
      )
      i++
    )
    list(out (out != upper))
  )
)

procedure( _abcZCtrlExtractEtchSub(layerStr)
  let( (slashPos clsPart subPart)
    when( stringp(layerStr)
      slashPos = nindex(layerStr "/")
      when( slashPos && slashPos > 1 && slashPos < strlen(layerStr)
        clsPart = upperCase(_abcTrim(substring(layerStr 1 (slashPos - 1))))
        when( clsPart == "ETCH"
          subPart = upperCase(_abcTrim(substring(layerStr (slashPos + 1) (strlen(layerStr) - slashPos))))
          when( subPart != ""
            subPart
          )
        )
      )
    )
  )
)

;-----------------------------------------------------------------------------
; Stackup Discovery Helpers
;-----------------------------------------------------------------------------

procedure( _abcZCtrlGetEtchLayerMap()
  let( (etchLayers layerTable idx layer)
    etchLayers = _abcGetEtchLayers()
    layerTable = makeTable("abcZCtrlEtchMap" nil)
    idx = 0
    foreach( layer etchLayers
      idx++
      when( stringp(layer) && layer != ""
        layerTable[upperCase(_abcTrim(layer))] = list(idx layer)
      )
    )
    list(etchLayers layerTable)
  )
)

;-----------------------------------------------------------------------------
; Physical CSet Resolution & Inheritance Precedence
;-----------------------------------------------------------------------------

procedure( _abcZCtrlGetPropPcs(obj)
  let( (raw clean)
    when( obj && obj->prop
      raw = obj->prop->PHYSICAL_CONSTRAINT_SET
      when( stringp(raw) || symbolp(raw)
        clean = _abcTrim(raw)
        when( clean != ""
          clean
        )
      )
    )
  )
)

procedure( _abcZCtrlResolveNetPhysicalCSet(net)
  let( (direct visited curLevel nextLevel cur candList g anc
        xnets diffpairs buses netgroups netclasses ownNc buckets bucket resolved)
    direct = _abcZCtrlGetPropPcs(net)
    if( direct then
      direct
    else
      visited = makeTable("abcZCtrlAncVis" nil)
      visited[net] = t
      curLevel = list(net)
      xnets = nil
      diffpairs = nil
      buses = nil
      netgroups = nil
      netclasses = nil

      while( curLevel
        nextLevel = nil
        foreach( cur curLevel
          candList = nil
          when( cur->parentGroups
            foreach( g cur->parentGroups
              candList = cons(g candList)
            )
          )
          when( (cur->objType == "net" || (cur->objType == "group" && cur->type == "XNET")) && cur->bus
            candList = cons(cur->bus candList)
          )
          when( cur->objType == "group" && cur->type == "XNET" && cur->diffpair
            candList = cons(cur->diffpair candList)
          )
          foreach( anc reverse(candList)
            when( anc && !visited[anc]
              visited[anc] = t
              nextLevel = cons(anc nextLevel)
              when( anc->objType == "group"
                cond(
                  (anc->type == "XNET"      xnets = cons(anc xnets))
                  (anc->type == "DIFF_PAIR" diffpairs = cons(anc diffpairs))
                  (anc->type == "BUS"       buses = cons(anc buses))
                  (anc->type == "NET_GROUP" netgroups = cons(anc netgroups))
                  (anc->type == "NETCLASS" && anc->physical
                    netclasses = cons(anc netclasses)
                  )
                )
              )
            )
          )
        )
        curLevel = reverse(nextLevel)
      )

      ownNc = axlNetClassGet(net 'physical t)
      when( ownNc && !visited[ownNc]
        netclasses = cons(ownNc netclasses)
      )

      buckets = list(
        reverse(xnets)
        reverse(diffpairs)
        reverse(buses)
        reverse(netgroups)
        reverse(netclasses)
      )
      resolved = nil
      foreach( bucket buckets
        unless( resolved
          foreach( anc bucket
            unless( resolved
              resolved = _abcZCtrlGetPropPcs(anc)
            )
          )
        )
      )
      resolved
    )
  )
)

procedure( _abcZCtrlGroupNetsByMatchingCSet(design)
  let( (csetTable net pcs netTbl csetNames csetKey)
    csetTable = makeTable("abcZCtrlByCset" nil)
    when( design && design->nets
      foreach( net design->nets
        when( net && net->objType == "net" && stringp(net->name) && net->name != ""
          pcs = _abcZCtrlResolveNetPhysicalCSet(net)
          when( pcs && _abcZCtrlIsMatchingName(pcs)
            netTbl = csetTable[pcs]
            unless( netTbl
              netTbl = makeTable("abcZCtrlCsetNets" nil)
              csetTable[pcs] = netTbl
            )
            netTbl[net->name] = net
          )
        )
      )
    )
    csetNames = nil
    foreach( csetKey csetTable
      csetNames = cons(csetKey csetNames)
    )
    csetNames = _abcSortNat(csetNames)
    list(csetNames csetTable)
  )
)

;-----------------------------------------------------------------------------
; Cleanup & Geometry Copy Helpers
;-----------------------------------------------------------------------------

procedure( _abcZCtrlForceSelectDeleteLayer(fullLayer)
  let( (objs o)
    axlClearSelSet()
    axlSetFindFilter(
      ?enabled '("NOALL" "TEXT" "LINES" "SHAPES" "FIGURES" "GROUPS")
      ?onButtons '("TEXT" "LINES" "SHAPES" "FIGURES" "GROUPS")
    )
    axlVisibleDesign(nil)
    axlVisibleLayer(fullLayer t)
    axlAddSelectAll()
    objs = setof(o axlGetSelSet() (null(o->layer) || upperCase(o->layer) == upperCase(fullLayer)))
    when( objs
      axlDeleteObject(objs)
    )
    axlClearSelSet()
    t
  )
)

procedure( _abcZCtrlClearLayerGeometry(fullLayer)
  axlDeleteByLayer(fullLayer 'fixed)
  _abcZCtrlForceSelectDeleteLayer(fullLayer)
  t
)

procedure( _abcZCtrlCopyCline(cline targetLayer)
  let( (rPath res)
    rPath = axlDB2Path(cline)
    if( rPath then
      res = axlDBCreatePath(rPath targetLayer 'line)
      if( res && car(res) then t else nil)
    else
      nil
    )
  )
)

;-----------------------------------------------------------------------------
; Core Runner (Decoupled Headless + Interactive API)
;-----------------------------------------------------------------------------

procedure( abcImpedanceControlRun()
  let( (design etchRes etchLayers etchMap etchCount csetRes matchedCsets csetTable
        tokenOwners collisionErr csetName tokInfo token wasSanitized
        clinesByIdx seenByIdx netTbl netKeys netKey net branch child etchSub etchInfo
        layerIdx layerSeen idx bucket etchName subName targetLayer
        targetPlan targetSubSet existingSubs sub fullLayer layerDb
        deletedLayers undeletableLayers createdSummary totalClinesCopied hadFatalError
        warnings errors errMsg warnMsg copiedCnt entry cline netName summaryLine ok)

    _abcResetLastResult("impedance_control")
    warnings = nil
    errors = nil
    design = axlDBGetDesign()

    if( !design then
      errMsg = "AB-Consult Impedance Control Error: no active design open."
      axlMsgPut("%s" errMsg)
      _abcRecordLastResult("impedance_control" nil ?errors list(errMsg))
    else
      axlDBRefreshId(nil)
      design = axlDBGetDesign()

      etchRes = _abcZCtrlGetEtchLayerMap()
      etchLayers = car(etchRes)
      etchMap = cadr(etchRes)
      etchCount = length(etchLayers)

      if( null(etchLayers) || etchCount == 0 then
        errMsg = "AB-Consult Impedance Control Error: no ETCH stackup layers found in design."
        axlMsgPut("%s" errMsg)
        _abcRecordLastResult("impedance_control" nil ?errors list(errMsg))
      else
        csetRes = _abcZCtrlGroupNetsByMatchingCSet(design)
        matchedCsets = car(csetRes)
        csetTable = cadr(csetRes)

        ; 1. Compute complete target subclass plan first (before touching existing layers)
        tokenOwners = makeTable("abcZCtrlTokenOwners" nil)
        targetPlan = nil
        targetSubSet = makeTable("abcZCtrlTargetSet" nil)
        collisionErr = nil

        foreach( csetName matchedCsets
          unless( collisionErr
            tokInfo = _abcZCtrlSanitizeToken(csetName)
            token = car(tokInfo)
            wasSanitized = cadr(tokInfo)
            when( wasSanitized
              axlMsgPut("AB-Consult Impedance Control Note: sanitized Physical CSet '%s' -> '%s' for subclass naming." csetName token)
            )
            if( tokenOwners[token] && tokenOwners[token] != csetName then
              collisionErr = sprintf(nil
                "AB-Consult Impedance Control Error: sanitized token '%s' for Physical CSet '%s' collides with '%s'."
                token csetName tokenOwners[token])
            else
              tokenOwners[token] = csetName

              clinesByIdx = makeTable("abcZCtrlClinesByIdx" nil)
              seenByIdx = makeTable("abcZCtrlSeenByIdx" nil)
              netTbl = csetTable[csetName]

              netKeys = nil
              when( netTbl
                foreach( netKey netTbl
                  netKeys = cons(netKey netKeys)
                )
              )
              netKeys = _abcSortNat(netKeys)

              foreach( netKey netKeys
                net = netTbl[netKey]
                when( net && net->branches
                  foreach( branch net->branches
                    when( branch && branch->children
                      foreach( child branch->children
                        when( child && child->objType == "path" && child->isEtch
                          etchSub = _abcZCtrlExtractEtchSub(child->layer)
                          when( etchSub
                            etchInfo = etchMap[etchSub]
                            when( etchInfo
                              layerIdx = car(etchInfo)
                              layerSeen = seenByIdx[layerIdx]
                              unless( layerSeen
                                layerSeen = makeTable("abcZCtrlLayerSeen" nil)
                                seenByIdx[layerIdx] = layerSeen
                              )
                              unless( layerSeen[child]
                                layerSeen[child] = t
                                clinesByIdx[layerIdx] = cons(list(child net->name) clinesByIdx[layerIdx])
                              )
                            )
                          )
                        )
                      )
                    )
                  )
                )
              )

              for( idx 1 etchCount
                bucket = clinesByIdx[idx]
                when( bucket
                  etchName = nth((idx - 1) etchLayers)
                  subName = sprintf(nil "Z-CTRL_%s_L%02d" token idx)
                  targetLayer = strcat("MANUFACTURING/" subName)
                  targetSubSet[upperCase(subName)] = t
                  targetPlan = cons(list(targetLayer subName etchName reverse(bucket)) targetPlan)
                )
              )
            )
          )
        )
        targetPlan = reverse(targetPlan)

        if( collisionErr then
          axlMsgPut("%s" collisionErr)
          _abcRecordLastResult("impedance_control" nil ?errors list(collisionErr))
        else
          existingSubs = _abcGetZCtrlSubclasses()
          createdSummary = nil
          totalClinesCopied = 0
          deletedLayers = nil
          undeletableLayers = nil
          hadFatalError = nil

          _abcWithSavedState(
            lambda( ()
              ; 2. Populate target subclasses in place (preserving Artwork Film membership)
              foreach( planItem targetPlan
                targetLayer = nth(0 planItem)
                subName     = nth(1 planItem)
                etchName    = nth(2 planItem)
                bucket      = nth(3 planItem)

                if( axlIsLayer(targetLayer) then
                  _abcZCtrlClearLayerGeometry(targetLayer)
                else
                  unless( axlLayerCreateNonConductor(targetLayer)
                    errMsg = sprintf(nil "AB-Consult Impedance Control Error: failed to create subclass %s." targetLayer)
                    axlMsgPut("%s" errMsg)
                    errors = cons(errMsg errors)
                    hadFatalError = t
                  )
                )

                when( axlIsLayer(targetLayer)
                  copiedCnt = 0
                  foreach( entry bucket
                    cline = car(entry)
                    netName = cadr(entry)
                    if( _abcZCtrlCopyCline(cline targetLayer) then
                      copiedCnt++
                    else
                      errMsg = sprintf(nil "AB-Consult Impedance Control Error: failed to copy cline on net '%s' to %s." netName targetLayer)
                      axlMsgPut("%s" errMsg)
                      errors = cons(errMsg errors)
                      hadFatalError = t
                    )
                  )
                  createdSummary = cons(list(targetLayer etchName copiedCnt) createdSummary)
                  totalClinesCopied = totalClinesCopied + copiedCnt
                )
              )

              ; 3. Remove obsolete Z-CTRL_* subclasses not in targetSubSet (or clear in place if film-referenced)
              foreach( sub existingSubs
                unless( targetSubSet[upperCase(sub)]
                  fullLayer = strcat("MANUFACTURING/" sub)
                  axlDeleteByLayer(fullLayer 'fixed)
                  layerDb = axlLayerGet(fullLayer)
                  when( layerDb
                    axlDeleteObject(layerDb)
                  )
                  when( axlIsLayer(fullLayer)
                    _abcZCtrlForceSelectDeleteLayer(fullLayer)
                    layerDb = axlLayerGet(fullLayer)
                    when( layerDb
                      axlDeleteObject(layerDb)
                    )
                  )
                  if( !axlIsLayer(fullLayer) then
                    deletedLayers = cons(fullLayer deletedLayers)
                  else
                    undeletableLayers = cons(fullLayer undeletableLayers)
                    warnMsg = sprintf(nil "Cleared geometry on obsolete %s, but subclass could not be deleted (referenced by an Artwork Film)." fullLayer)
                    axlMsgPut("AB-Consult Impedance Control Warning: %s" warnMsg)
                    warnings = cons(warnMsg warnings)
                  )
                )
              )
            )
          )

          ; Ensure all Z-CTRL_* subclasses stay hidden after visibility restore
          foreach( sub _abcGetZCtrlSubclasses()
            axlVisibleLayer(strcat("MANUFACTURING/" sub) nil)
          )
          axlVisibleUpdate(t)

          createdSummary = reverse(createdSummary)
          deletedLayers = reverse(deletedLayers)
          undeletableLayers = reverse(undeletableLayers)
          warnings = reverse(warnings)
          errors = reverse(errors)

          if( undeletableLayers then
            axlMsgPut("AB-Consult Impedance Control: removed %d obsolete Z-CTRL_* subclass(es); %d film-referenced obsolete subclass(es) cleared in place."
              length(deletedLayers) length(undeletableLayers))
          else
            axlMsgPut("AB-Consult Impedance Control: removed %d obsolete Z-CTRL_* subclass(es)."
              length(deletedLayers))
          )

          if( null(matchedCsets) then
            axlMsgPut("AB-Consult Impedance Control: no Physical CSets matching ^Z[0-9]+ applied to nets.")
          else
            axlMsgPut("AB-Consult Impedance Control: matched %d Physical CSet(s): %s"
              length(matchedCsets) buildString(matchedCsets ", "))
          )

          foreach( summaryLine createdSummary
            axlMsgPut("  %s (%s): %d clines" car(summaryLine) cadr(summaryLine) caddr(summaryLine))
          )

          axlMsgPut("AB-Consult Impedance Control: updated %d subclass(es), copied %d cline(s)."
            length(createdSummary) totalClinesCopied)
          axlMsgPut("AB-Consult Impedance Control: save the .brd file to persist generated subclasses.")

          ok = !hadFatalError
          _abcRecordLastResult("impedance_control" ok
            ?warnings warnings
            ?errors errors
            ?details list(nil
              'matchedCsets matchedCsets
              'createdSubclasses mapcar(lambda((s) car(s)) createdSummary)
              'totalClinesCopied totalClinesCopied
              'deletedLayers deletedLayers
              'undeletableLayers undeletableLayers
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

procedure( abcImpedanceControlCmd(@rest args)
  let( (errMsg)
    cond(
      (null(args)
        abcImpedanceControlRun()
      )
      (!_abcIsBatchModeArg(car(args))
        errMsg = sprintf(nil "Unknown argument %L (use no args or 'batch')." car(args))
        _abcResetLastResult("impedance_control")
        _abcRecordLastResult("impedance_control" nil ?errors list(errMsg))
        axlMsgPut("AB-Consult Impedance Control Error: %s" errMsg)
        nil
      )
      (cdr(args)
        errMsg = sprintf(nil "Too many arguments (%d given; expected no args or 'batch')." length(args))
        _abcResetLastResult("impedance_control")
        _abcRecordLastResult("impedance_control" nil ?errors list(errMsg))
        axlMsgPut("AB-Consult Impedance Control Error: %s" errMsg)
        nil
      )
      (t
        abcImpedanceControlRun()
      )
    )
  )
)

axlCmdRegister("abc_impedance_control" 'abcImpedanceControlCmd ?cmdType "general")
