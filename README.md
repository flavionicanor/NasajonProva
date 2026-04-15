# Desafio Técnico Nasajon — Flávio Rosa Nicanor de Souza

## Linguagem utilizada
Delphi — trabalho com Delphi há mais de 15 anos, então faz sentido 
usar o que eu domino bem em vez de forçar outra linguagem só pra parecer moderno.

## Como rodar
1. Compilar o projeto `NasajonChallenge.dpr` no Delphi 10 ou superior
2. Colocar o `input.csv` na mesma pasta do executável gerado
3. Executar e informar o e-mail e senha cadastrados no Supabase
4. O programa faz o resto sozinho e exibe o score no final

## O que o programa faz
- Faz login no Supabase e obtém o ACCESS_TOKEN
- Baixa todos os municípios do IBGE de uma vez (uns 5.570)
- Lê o input.csv e tenta casar cada município com o da base do IBGE
- Gera o resultado.csv
- Calcula as estatísticas e envia pra Edge Function
- Imprime o score retornado

## Decisões técnicas

**Matching em duas etapas**

Primeiro tento um match exato — só normalizo o texto 
(tiro acento, coloco tudo minúsculo) e comparo. Resolve a maioria dos casos.

Se não achar, parto pra busca fuzzy usando distância de Levenshtein. 
O motivo é simples: o CSV tinha erros de digitação propositais 
("Curitba", "Belo Horzionte", "Santoo Andre") que a normalização 
sozinha não resolveria.

**Tratamento de ambiguidade**

"Santoo Andre" ficava empatado entre Santo André/SP e Santo André/PB 
— ambos com distância 1. Como não dá pra saber qual é o correto com 
segurança, marquei como NAO_ENCONTRADO. 
Forçar um dos dois seria chute.

**Separador decimal**

Windows em português usa vírgula como decimal por padrão, 
o que quebrava o JSON enviado pra API. 
Resolvi forçando TFormatSettings com ponto decimal na hora de montar o JSON.

**Por que carregar tudo em memória**

Poderia fazer uma chamada pra API do IBGE por município, 
mas seriam 10 chamadas HTTP em sequência. 
Preferi carregar tudo de uma vez e fazer o matching localmente — 
mais rápido e sem depender da API ficar estável durante o processamento.