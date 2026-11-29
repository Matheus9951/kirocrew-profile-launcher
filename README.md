# Kiro Crew Profile Launcher

Launcher para Windows que roda várias instâncias isoladas do [Kiro Crew](https://kiro.dev) no mesmo computador. Cada perfil tem memória, sessões, ajustes, porta e conta Kiro próprios, e um perfil não vê os dados dos outros.

## Recursos

- Tela inicial com um cartão por perfil e o estado de cada um (rodando ou parado).
- Atalhos de teclado: `1` a `9` abrem um perfil, `Enter` abre o perfil padrão e `Esc` fecha.
- Auto-abrir: o perfil padrão abre sozinho depois de N segundos.
- Gerenciador de perfis: criar, duplicar, renomear, mudar ícone e cor, tornar padrão, parar e remover da lista.
- Conta Kiro por perfil: entrar com Identity Center, Builder ID, Google ou GitHub (`kirocrew kas login`).
- Atalhos rápidos para a pasta de dados, a memória e os logs, mais o tamanho dos dados e um backup `.zip`.
- Atalho direto na área de trabalho que abre um perfil sem passar pela tela inicial.

## Requisitos

- Windows 10 ou 11 com Windows PowerShell 5.1 (já vem no Windows).
- Kiro Crew Desktop instalado no caminho padrão (`%LOCALAPPDATA%\Programs\KiroCrew`).
- Política de execução que deixa rodar scripts locais, por exemplo `RemoteSigned` para o usuário atual:

```powershell
Set-ExecutionPolicy -Scope CurrentUser RemoteSigned
```

## Instalação

1. Copie a pasta para um lugar fixo, por exemplo `%USERPROFILE%\.kiro\profile-launcher`.
2. Dê dois cliques em `iniciar-kirocrew.bat`.
3. Opcional: crie um atalho na área de trabalho que aponte para o `iniciar-kirocrew.bat`.

Na primeira vez, o launcher cria o arquivo `perfis.json` ao lado do script com dois perfis: Pessoal (os dados normais do Kiro Crew) e Trabalho (pasta e porta separadas).

## Como funciona o isolamento

| Item | Perfil principal | Outros perfis |
|---|---|---|
| Dados (`KIROCREW_HOME`) | `%USERPROFILE%\.kiro\crew` | `%USERPROFILE%\.kiro\crew-<id>` |
| Porta (`KIROCREW_PORT`) | padrão do app | 8802, 8803... |
| Dados do Electron (`--user-data-dir`) | padrão do app | `%APPDATA%\KiroCrew-<id>` |
| Conta Kiro | a do próprio perfil ou a do kiro-cli | a do próprio perfil ou a do kiro-cli |

Um perfil sem login próprio usa o login do `kiro-cli`, que é o mesmo para todos os perfis. Para separar a conta, use **Gerenciar perfis > Conta Kiro deste perfil > Entrar com esta conta**. O login fica no cofre da pasta de dados daquele perfil.

## Privacidade

O arquivo `perfis.json` guarda os seus perfis, contas e caminhos. Ele está no `.gitignore` e não deve ser publicado.

## Antivírus

O launcher não esconde a janela do PowerShell com `wscript`, `.vbs` ou `conhost --headless`. Antivírus corporativos (por exemplo o Kaspersky) marcam esses atalhos como `HEUR:Trojan.WinLNK.Agent.gen`. A janela do console aparece por 1 ou 2 segundos e some quando a tela do launcher abre.

## Teste sem abrir janela

```powershell
powershell -NoProfile -STA -File .\iniciar-kirocrew.ps1 -Snapshot .\launcher.png
powershell -NoProfile -STA -File .\iniciar-kirocrew.ps1 -Snapshot .\manager.png -Manager
```

## Licença

[MIT](LICENSE)
