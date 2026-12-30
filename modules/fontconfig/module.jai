libfontconfig :: #library,system "fontconfig";

FcChar8 :: u8;
FcBool  :: s32;

FcPattern :: struct {}  // opaque
FcConfig  :: struct {}  // opaque

FcResult :: enum s32 {
    Match        :: 0;
    NoMatch      :: 1;
    TypeMismatch :: 2;
    NoId         :: 3;
    OutOfMemory  :: 4;
}

FcMatchKind :: enum s32 {
    Pattern :: 0;
    Font    :: 1;
    Scan    :: 2;
}

// Property names for FcPatternGet*
FC_FILE   :: "file";
FC_FAMILY :: "family";

FcNameParse         :: (name: *FcChar8) -> *FcPattern #foreign libfontconfig;
FcConfigSubstitute  :: (config: *FcConfig, p: *FcPattern, kind: FcMatchKind) -> FcBool #foreign libfontconfig;
FcDefaultSubstitute :: (pattern: *FcPattern) #foreign libfontconfig;
FcFontMatch         :: (config: *FcConfig, p: *FcPattern, result: *FcResult) -> *FcPattern #foreign libfontconfig;
FcPatternGetString  :: (p: *FcPattern, object: *u8, n: s32, s: **FcChar8) -> FcResult #foreign libfontconfig;
FcPatternDestroy    :: (p: *FcPattern) #foreign libfontconfig;
