# 🏝️ Arquipélago

Jogo de estratégia por turnos, em 3D, para telemóvel e browser. Contra bots (4 a 6 jogadores) ou online, com salas, nicknames únicos e ranking.

## 1. Só jogar contra bots (sem servidor)
Basta publicar este repositório no GitHub Pages (Settings → Pages → Source: **GitHub Actions**). O treino, o 3D, o XP, as conquistas e os temas funcionam logo.

## 2. Ligar o online (Supabase, grátis)
1. Cria uma conta em supabase.com e um projeto novo.
2. **SQL Editor** → cola o conteúdo de `supabase/schema.sql` → *Run*.
3. **Authentication → Sign In / Providers**: liga **Anonymous sign-ins** e deixa o **Email** ligado. Para contas instantâneas, desliga **Confirm email** (se ficar ligado, quem se regista tem de confirmar o email primeiro). O login com **Google** é opcional (liga o fornecedor Google e põe o endereço do teu site em *URL Configuration*).
4. **Project Settings → API** → copia o *Project URL* e a chave *anon public*.
5. Abre `config.js` e preenche:
   ```js
   window.ARQ_CONFIG={url:"https://xxxx.supabase.co",key:"a-tua-chave-anon"};
   ```
6. Faz commit/push. O GitHub Pages publica sozinho. Pronto: nicknames únicos, salas, procura de partida, regresso à partida, emotes e ranking.

A chave `anon` é pública por desenho; quem protege os dados são as regras de segurança do `schema.sql` (Row Level Security).

## O que o servidor garante
- **Nickname único:** o primeiro a reservar fica com ele; ninguém o pode roubar nem falsificar.
- **Jogadas:** cada jogador só consegue escrever jogadas no seu lugar, e o registo é só de acrescentar (ninguém altera nem apaga o passado). Como todos os telemóveis voltam a verificar cada jogada pelas regras, uma jogada ilegal é ignorada por todos.
- **Ranking:** só o servidor o escreve. Um resultado **Ranked** só conta quando a **maioria** dos jogadores reais indica o mesmo vencedor (uma pessoa sozinha não consegue dar-se pontos), e só em salas 100% humanas.
- **Dados:** cada lançamento é sorteado pelo servidor, em sequência, e todos veem o mesmo resultado. Uma jogada com dados falsos é recusada pelo servidor.
- **Contas:** nível, XP e conquistas guardam-se na conta e seguem-te para qualquer telemóvel. O **Ranked exige conta** (convidados não se sentam em salas Ranked).
- **Abandono:** a penalização (−30 pontos e 10 min sem Ranked) só se aplica a quem esteve mesmo ausente há mais de 60 s.

## Limites conhecidos (para uma segunda fase)
- O mapa, os desempates (roubos do salteador, descartes) e as decisões dos bots ainda vêm de uma semente pública. Só os dados são sorteados pelo servidor.
- O desbloqueio do Ranked aos 16 jogos conta jogos neste dispositivo; para ser à prova de batota o servidor teria de os contar.
- Para um mundo todo: ativar CAPTCHA/limites de pedidos no Supabase.

## Ficheiros
- `index.html`: o jogo (three.js por CDN).
- `backend.js` + `config.js`: ligação ao Supabase.
- `supabase/schema.sql`: tabelas, regras de segurança e funções do servidor.
- `.github/workflows/pages.yml`: publicação automática.
