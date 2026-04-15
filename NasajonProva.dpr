program NasajonProva;

{$APPTYPE CONSOLE}

{$R *.res}

uses
  System.SysUtils,
  System.Classes,
  System.JSON,
  System.Net.HttpClient,
  System.Net.URLClient,
  System.Math,
  System.Generics.Collections;

// =========================================================
// CONSTANTES
// =========================================================
const
  SUPABASE_URL      = 'https://mynxlubykylncinttggu.supabase.co';
  SUPABASE_ANON_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.' +
    'eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Im15bnhsdWJ5a3lsbmNpbnR0Z2d1Iiwi' +
    'cm9sZSI6ImFub24iLCJpYXQiOjE3NjUxODg2NzAsImV4cCI6MjA4MDc2NDY3MH0.' +
    'Z-zqiD6_tjnF2WLU167z7jT5NzZaG72dWH0dpQW1N-Y';
  EDGE_URL   = 'https://mynxlubykylncinttggu.functions.supabase.co/ibge-submit';
  IBGE_URL   = 'https://servicodados.ibge.gov.br/api/v1/localidades/municipios';
  FUZZY_MAX  = 2; // distância Levenshtein máxima aceita


// =========================================================
// TIPOS
// =========================================================
type
  TIBGEmun = record
    Id : Integer;
    Nome : string;
    Norm : string; // minúsculo sem acento
    UF : string;
    Regiao : string;
  end;

  TResultado = record
    MunInput : string;
    PopInput : Int64;
    MunIBGE  : string;
    UF       : string;
    Regiao   : string;
    IdIBGE   : Integer;
    Status   : string;
  end;

// =========================================================
// VARIÁVEIS GLOBAIS
// =========================================================
var
  GToken : string;
  GIBGELista : array of TIBGEmun;
  GResultados : array of TResultado;

// =========================================================
// UTILITÁRIOS
// =========================================================

// Remove acentos e converte para minúsculo
function Normalize(const S : String) : String;
Var
  I : Integer;
Begin
  Result := Trim(LowerCase(S));
  for I := 1 to Length(Result) do
    case Result[I] of
      'á','à','ã','â','ä': Result[I] := 'a';
      'é','è','ê','ë'    : Result[I] := 'e';
      'í','ì','î','ï'    : Result[I] := 'i';
      'ó','ò','õ','ô','ö': Result[I] := 'o';
      'ú','ù','û','ü'    : Result[I] := 'u';
      'ç'                : Result[I] := 'c';
    end;
End;

// Distância de Levenshtein — mede o quanto dois textos diferem
// Ex: "curitba" vs "curitiba" = distância 1 (falta um 'i')
function Levenshtein(const A, B: string): Integer;
var
  I, J, Cost : Integer;
  D : array of array of Integer;
begin
  if A = B then Exit(0);
  if A = '' then Exit(Length(B));
  if B = '' then Exit(Length(A));

  SetLength(D, Length(A) + 1, Length(B) + 1);
  for I := 0 to Length(A) do D[I, 0] := I;
  for J := 0 to Length(B) do D[0, J] := J;

  for I := 1 to Length(A) do
    for J := 1 to Length(B) do
    begin
      if A[I] = B[J] then Cost := 0 else Cost := 1;
      D[I, J] := Min(Min(D[I-1, J] + 1, D[I, J-1] + 1), D[I-1, J-1] + Cost);
    end;

  Result := D[Length(A), Length(B)];

end;

// =========================================================
// HTTP
// =========================================================
function HttpGet(const URL : String ) : String;
var
  Http : THTTPClient;
begin
  Http := THTTPClient.Create;
  try
    Result := Http.Get(URL).ContentAsString(TEncoding.UTF8);
  finally
    Http.Free;
  end;
end;

function HttpPost(const URL, Body, AuthToken: string): string;
var
  Http  : THTTPClient;
  Stream: TStringStream;
  Hdrs  : TNetHeaders;
begin
  Http   := THTTPClient.Create;
  Stream := TStringStream.Create(Body, TEncoding.UTF8);
  try
    SetLength(Hdrs, 2);
    Hdrs[0] := TNameValuePair.Create('apikey', SUPABASE_ANON_KEY);
    Hdrs[1] := TNameValuePair.Create('Content-Type', 'application/json');

    if AuthToken <> '' then
    begin
      SetLength(Hdrs, 3);
      Hdrs[2] := TNameValuePair.Create('Authorization', 'Bearer ' + AuthToken);
    end;

    Result := Http.Post(URL, Stream, nil, Hdrs).ContentAsString(TEncoding.UTF8);
  finally
    Stream.Free;
    Http.Free;
  end;
end;

// =========================================================
// ETAPA 1 — Login no Supabase
// =========================================================
procedure DoLogin(const Email, Senha: string);
var
  Resp: string;
  JSON: TJSONObject;
begin
  Writeln('[1] Fazendo login no Supabase...');
  Resp := HttpPost(
    SUPABASE_URL + '/auth/v1/token?grant_type=password',
    Format('{"email":"%s","password":"%s"}', [Email, Senha]),
    ''
  );

  JSON := TJSONObject.ParseJSONValue(Resp) as TJSONObject;
  try
    if (JSON = nil) or not JSON.TryGetValue<string>('access_token', GToken) then
      raise Exception.CreateFmt('Login falhou. Resposta: %s', [Resp]);
    Writeln('    Login OK! Token obtido.');
  finally
    JSON.Free;
  end;
end;

// =========================================================
// ETAPA 2 — Carrega todos os municípios do IBGE
// =========================================================
procedure LoadIBGE;
var
  Resp            : string;
  Arr             : TJSONArray;
  Item            : TJSONValue;
  Obj             : TJSONObject;
  Micro, Meso     : TJSONObject;
  UFObj, RegObj   : TJSONObject;
  I               : Integer;
  UFSigla, RegNome: string;
begin
  Writeln('[2] Carregando municípios do IBGE (aguarde)...');
  Resp := HttpGet(IBGE_URL);

  Arr := TJSONObject.ParseJSONValue(Resp) as TJSONArray;
  try
    if Arr = nil then
      raise Exception.Create('Erro ao parsear resposta do IBGE.');

    SetLength(GIBGELista, Arr.Count);
    I := 0;

    for Item in Arr do
    begin
      try
        Obj      := Item as TJSONObject;
        UFSigla  := '';
        RegNome  := '';

        // Navega com segurança — qualquer nil no caminho pula o município
        Micro := Obj.GetValue('microrregiao') as TJSONObject;
        if Micro = nil then Continue;

        Meso := Micro.GetValue('mesorregiao') as TJSONObject;
        if Meso = nil then Continue;

        UFObj := Meso.GetValue('UF') as TJSONObject;
        if UFObj = nil then Continue;

        RegObj := UFObj.GetValue('regiao') as TJSONObject;
        if RegObj = nil then Continue;

        UFSigla := (UFObj.GetValue('sigla') as TJSONString).Value;
        RegNome := (RegObj.GetValue('nome') as TJSONString).Value;

        GIBGELista[I].Id     := StrToIntDef(Obj.GetValue('id').Value, 0);
        GIBGELista[I].Nome   := (Obj.GetValue('nome') as TJSONString).Value;
        GIBGELista[I].Norm   := Normalize(GIBGELista[I].Nome);
        GIBGELista[I].UF     := UFSigla;
        GIBGELista[I].Regiao := RegNome;
        Inc(I);

      except
        // Ignora municípios com estrutura inesperada e continua
      end;
    end;

    // Ajusta o tamanho real do array (alguns podem ter sido pulados)
    SetLength(GIBGELista, I);

  finally
    Arr.Free;
  end;

  Writeln(Format('    %d municípios carregados.', [Length(GIBGELista)]));
end;
// =========================================================
// MATCHING — Busca município por nome (exato ou fuzzy)
// =========================================================
function FindMunicipio(const Nome: string): Integer;
var
  NomeNorm            : string;
  I, BestIdx, Dist    : Integer;
  BestDist, MatchCount: Integer;
begin
  NomeNorm := Normalize(Nome);

  // 1ª passagem: match exato normalizado
  // Conta quantos municípios têm o mesmo nome normalizado
  BestIdx    := -1;
  MatchCount := 0;
  for I := 0 to High(GIBGELista) do
    if GIBGELista[I].Norm = NomeNorm then
    begin
      Inc(MatchCount);
      if BestIdx = -1 then BestIdx := I;
      if GIBGELista[I].UF = 'SP' then BestIdx := I; // prefere SP em caso de empate
    end;

  if MatchCount >= 1 then
    Exit(BestIdx); // achou exato (1 ou mais → pega o preferido)

  // 2ª passagem: fuzzy (Levenshtein)
  // Se houver EMPATE na menor distância → NAO_ENCONTRADO (ambíguo)
  BestIdx    := -1;
  BestDist   := MaxInt;
  MatchCount := 0;

  for I := 0 to High(GIBGELista) do
  begin
    Dist := Levenshtein(NomeNorm, GIBGELista[I].Norm);
    if Dist < BestDist then
    begin
      BestDist   := Dist;
      BestIdx    := I;
      MatchCount := 1;
    end
    else if Dist = BestDist then
      Inc(MatchCount); // conta empates
  end;

  // Só aceita o fuzzy se:
  // 1. Distância dentro do threshold
  // 2. NÃO há empate (candidato único)
  if (BestDist <= FUZZY_MAX) and (MatchCount = 1) then
    Result := BestIdx
  else
    Result := -1; // ambíguo ou não encontrado
end;

// =========================================================
// ETAPA 3 — Processa o input.csv
// =========================================================
procedure ProcessCSV(const FileName: string);
var
  Lines : TStringList;
  I, Idx: Integer;
  Parts : TArray<string>;
  Res   : TResultado;
begin
  Writeln('[3] Processando municípios...');
  Lines := TStringList.Create;
  try
    Lines.LoadFromFile(FileName, TEncoding.UTF8);
    SetLength(GResultados, Lines.Count - 1);

    for I := 1 to Lines.Count - 1 do
    begin
      if Trim(Lines[I]) = '' then Continue;

      Parts := Lines[I].Split([',']);
      Res.MunInput := Trim(Parts[0]);
      Res.PopInput := StrToInt64Def(Trim(Parts[1]), 0);

      Idx := FindMunicipio(Res.MunInput);

      if Idx >= 0 then
      begin
        Res.MunIBGE := GIBGELista[Idx].Nome;
        Res.UF      := GIBGELista[Idx].UF;
        Res.Regiao  := GIBGELista[Idx].Regiao;
        Res.IdIBGE  := GIBGELista[Idx].Id;
        Res.Status  := 'OK';
      end
      else
      begin
        Res.MunIBGE := '';
        Res.UF      := '';
        Res.Regiao  := '';
        Res.IdIBGE  := 0;
        Res.Status  := 'NAO_ENCONTRADO';
      end;

      GResultados[I - 1] := Res;
      Writeln(Format('    %-20s -> %-25s [%s] %s',
        [Res.MunInput, Res.MunIBGE, Res.Status, Res.UF]));
    end;
  finally
    Lines.Free;
  end;
end;

// =========================================================
// ETAPA 4 — Gera resultado.csv
// =========================================================
procedure GerarCSV(const FileName: string);
var
  Lines: TStringList;
  R    : TResultado;
  Linha: string;
begin
  Writeln('[4] Gerando resultado.csv...');
  Lines := TStringList.Create;
  try
    Lines.Add('municipio_input,populacao_input,municipio_ibge,uf,regiao,id_ibge,status');

    for R in GResultados do
    begin
      if R.Status = 'OK' then
        Linha := Format('%s,%d,%s,%s,%s,%d,%s',
          [R.MunInput, R.PopInput, R.MunIBGE, R.UF, R.Regiao, R.IdIBGE, R.Status])
      else
        Linha := Format('%s,%d,,,,,%s', [R.MunInput, R.PopInput, R.Status]);

      Lines.Add(Linha);
    end;

    Lines.SaveToFile(FileName, TEncoding.UTF8);
    Writeln('    resultado.csv gerado!');
  finally
    Lines.Free;
  end;
end;

// =========================================================
// ETAPA 5 — Calcula estatísticas e envia para a API
// =========================================================
procedure CalcAndSubmit;
var
  R                                          : TResultado;
  TotalMun, TotalOK, TotalNaoEnc, TotalErrApi: Integer;
  PopTotalOK                                 : Int64;
  RegSoma                                    : TDictionary<string, Int64>;
  RegCount                                   : TDictionary<string, Integer>;
  RegKey                                     : string;
  MediasJSON, StatsJSON, Resp, Feedback      : string;
  RespJSON                                   : TJSONObject;
  Score                                      : Double;
  SB                                         : TStringBuilder;
  First                                      : Boolean;
  FS                                         : TFormatSettings; // << NOVO
begin
  Writeln('[5] Calculando estatísticas...');

  // Força ponto como separador decimal no JSON
  FS                := TFormatSettings.Create;
  FS.DecimalSeparator   := '.';
  FS.ThousandSeparator  := ',';

  TotalMun     := Length(GResultados);
  TotalOK      := 0;
  TotalNaoEnc  := 0;
  TotalErrApi  := 0;
  PopTotalOK   := 0;

  RegSoma  := TDictionary<string, Int64>.Create;
  RegCount := TDictionary<string, Integer>.Create;
  try
    for R in GResultados do
    begin
      if R.Status = 'OK' then
      begin
        Inc(TotalOK);
        Inc(PopTotalOK, R.PopInput);

        if RegSoma.ContainsKey(R.Regiao) then
        begin
          RegSoma[R.Regiao]  := RegSoma[R.Regiao]  + R.PopInput;
          RegCount[R.Regiao] := RegCount[R.Regiao] + 1;
        end
        else
        begin
          RegSoma.Add(R.Regiao, R.PopInput);
          RegCount.Add(R.Regiao, 1);
        end;
      end
      else if R.Status = 'NAO_ENCONTRADO' then
        Inc(TotalNaoEnc)
      else if R.Status = 'ERRO_API' then
        Inc(TotalErrApi);
    end;

    // Monta JSON das médias usando FS para forçar ponto decimal
    SB    := TStringBuilder.Create;
    First := True;
    for RegKey in RegSoma.Keys do
    begin
      if not First then SB.Append(',');
      SB.Append(Format('"%s":%.2f',
        [RegKey, RegSoma[RegKey] / RegCount[RegKey]], FS)); // << passa o FS aqui
      First := False;
    end;
    MediasJSON := SB.ToString;
    SB.Free;

    StatsJSON := Format(
      '{"stats":{"total_municipios":%d,"total_ok":%d,' +
      '"total_nao_encontrado":%d,"total_erro_api":%d,' +
      '"pop_total_ok":%d,"medias_por_regiao":{%s}}}',
      [TotalMun, TotalOK, TotalNaoEnc, TotalErrApi, PopTotalOK, MediasJSON]
    );

    Writeln('');
    Writeln('=== ESTATÍSTICAS ===');
    Writeln(Format('  Total municípios  : %d', [TotalMun]));
    Writeln(Format('  Total OK          : %d', [TotalOK]));
    Writeln(Format('  Não encontrados   : %d', [TotalNaoEnc]));
    Writeln(Format('  Erros de API      : %d', [TotalErrApi]));
    Writeln(Format('  Pop. total OK     : %d', [PopTotalOK]));
    Writeln('');
    Writeln('JSON enviado: ' + StatsJSON); // para conferir antes de enviar

    Writeln('[6] Enviando para a API de correção...');
    Resp := HttpPost(EDGE_URL, StatsJSON, GToken);
    Writeln('    Resposta recebida!');
    Writeln('');

    RespJSON := TJSONObject.ParseJSONValue(Resp) as TJSONObject;
    try
      if RespJSON <> nil then
      begin
        if RespJSON.TryGetValue<Double>('score', Score) then
          Writeln(Format('>>> SCORE: %.2f <<<', [Score]));
        if RespJSON.TryGetValue<string>('feedback', Feedback) then
          Writeln('>>> FEEDBACK: ' + Feedback);
        Writeln('');
        Writeln('Resposta completa: ' + Resp);
      end
      else
        Writeln('Resposta: ' + Resp);
    finally
      RespJSON.Free;
    end;

  finally
    RegSoma.Free;
    RegCount.Free;
  end;
end;

// =========================================================
// MAIN
// =========================================================
var
  Email, Senha: string;

begin
  try
    Writeln('========================================');
    Writeln('  NASAJON - DESAFIO TÉCNICO - DELPHI   ');
    Writeln('========================================');
    Writeln('');

    // Credenciais do Supabase (conta que você criou)
    Write('E-mail: ');
    Readln(Email);
    Write('Senha : ');
    Readln(Senha);
    Writeln('');

    DoLogin(Email, Senha);
    LoadIBGE;
    ProcessCSV('input.csv');
    GerarCSV('resultado.csv');
    CalcAndSubmit;

    Writeln('');
    Writeln('Prova concluída! Verifique o score acima.');

  except
    on E: Exception do
      Writeln('ERRO: ' + E.Message);
  end;

  Writeln('Pressione ENTER para sair...');
  Readln;
end.
